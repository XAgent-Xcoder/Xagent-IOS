// P1-2: switching away from a running remote session quiets its token stream
// after a short grace; switching back restores it. A relay (isLocal: false)
// connection is required so ChatController takes the _onViewed path.
import 'dart:async';

import 'package:xagent/state/chat_state.dart';
import 'package:xagent/state/connection_state.dart';
import 'package:xagent/state/sessions_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../remote/support/ready_mux.dart';

class _Connection extends Notifier<AsyncValue<HostConnection?>> {
  @override
  AsyncValue<HostConnection?> build() => const AsyncData(null);
  void use(DshClient? client, {String label = 'probe', bool isLocal = false}) =>
      state = AsyncData(
        client == null ? null : HostConnection(client: client, label: label, isLocal: isLocal),
      );
}

final _connection = NotifierProvider<_Connection, AsyncValue<HostConnection?>>(_Connection.new);

class _Carrier extends DshCarrier {
  _Carrier(this.name);
  final String name;

  @override
  String get kind => 'quiet-controlled';
  @override
  DshTracer? get tracer => null;
  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      const RpcOk(null);
  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw StateError('No network expected in this probe');
  @override
  Future<void> close() async {}
}

class _Client extends DshClient {
  _Client(this.wire) : super.withCarrier(wire);
  final _Carrier wire;
  final _mux = ReadyMux();
  @override
  DshMux get mux => _mux;
  final streams = <String, StreamController<DshEvent>>{};

  /// The [WatchOptions] the controller used on every watch, in call order.
  /// assistantStream: false means the token stream is quieted.
  final watchOptions = <WatchOptions>[];

  @override
  Stream<HostEvent> get hostEvents => Stream.empty();

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    watchOptions.add(options);
    return streams.putIfAbsent(sessionId, () => StreamController<DshEvent>.broadcast()).stream;
  }

  /// Pushes a running snapshot + status so the controller's _transcript.running
  /// is true. Without it, _reconsiderQuiet stays off and the stream never quiets.
  void running(String sessionId) {
    final stream = streams[sessionId]!;
    stream.add(
      SessionSnapshotEvent.fromJson(sessionId, {
        'cursor': -1,
        'records': <Object?>[],
        'projections': {'asOfSeq': -1, 'values': {'inbox': {'next-turn': <Object?>[], 'next-step': <Object?>[]}}},
      }),
    );
    stream.add(SessionStatusEvent(sessionId, true));
  }

  Future<void> finish() async {
    for (final c in streams.values) await c.close();
    await close();
  }
}

class _Harness {
  _Harness() {
    c = ProviderContainer(overrides: [
      activeConnectionProvider.overrideWith((ref) => ref.watch(_connection)),
    ]);
    // Keep the controller alive so switching sessions doesn't dispose it.
    c.listen(chatProvider('S'), (_, _) {});
  }
  late final ProviderContainer c;
  final clients = <_Client>[];
  _Client client(String name) {
    final client = _Client(_Carrier(name));
    clients.add(client);
    return client;
  }

  ChatController get chat => c.read(chatProvider('S').notifier);
  ChatState get state => c.read(chatProvider('S'));
  Future<void> use(_Client? client) async {
    c.read(_connection.notifier).use(client, isLocal: false);
    await c.pump();
  }

  Future<void> running(_Client client, {String sessionId = 'S'}) async {
    client.running(sessionId);
    await flush();
    expect(c.read(chatProvider(sessionId)).running, isTrue, reason: 'Controller must see a live running session');
  }

  Future<void> switchSession(String? sessionId) async {
    c.read(currentSessionProvider.notifier).select(sessionId);
    await c.pump();
  }

  /// Elapses real wall-clock time (the grace timers fire against the event loop).
  Future<void> sleep(Duration d) => Future<void>.delayed(d);

  Future<void> close() async {
    c.dispose();
    for (final client in clients) await client.finish();
  }
}

Future<void> flush() => Future<void>.delayed(const Duration(milliseconds: 60));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('switching away quiets the token stream; switching back restores it', () async {
    final h = _Harness();
    addTearDown(h.close);
    // The controller reads currentSessionProvider at build time. 'S' must
    // already be the current session, or it starts in the unviewed state and
    // the switchQuietAfter timer fires before the test can assert.
    await h.switchSession('S');
    final client = h.client('relay');
    await h.use(client);
    await h.running(client);
    expect(client.watchOptions.last.assistantStream, isTrue, reason: 'Initial watch carries the token stream');

    // Switch to another session: after the grace, the running conversation
    // quiets its assistantStream (a second watch call with assistantStream: false).
    await h.switchSession('OTHER');
    await h.sleep(ChatController.switchQuietAfter + const Duration(milliseconds: 100));
    expect(client.watchOptions.length, greaterThan(1), reason: 'Controller re-watches on the quiet transition');
    expect(client.watchOptions.last.assistantStream, isFalse, reason: 'Token stream is quieted while unviewed');

    // Switch back: the token stream is restored (assistantStream: true).
    await h.switchSession('S');
    await h.sleep(ChatController.switchQuietAfter);
    expect(client.watchOptions.last.assistantStream, isTrue, reason: 'Token stream is restored when the session is viewed again');
  });

  test('the stream stays live while the session is viewed', () async {
    final h = _Harness();
    addTearDown(h.close);
    await h.switchSession('S'); // Set current before the controller builds, so _onViewed(true) fires
    final client = h.client('relay');
    await h.use(client);
    await h.running(client);
    expect(client.watchOptions.last.assistantStream, isTrue);

    // Pump well past the grace while the session is current: no re-watch,
    // no quieting.
    await h.sleep(ChatController.switchQuietAfter + const Duration(seconds: 1));
    expect(client.watchOptions.length, 1, reason: 'No re-watch while the session is viewed');
    expect(client.watchOptions.last.assistantStream, isTrue);
  });
}
