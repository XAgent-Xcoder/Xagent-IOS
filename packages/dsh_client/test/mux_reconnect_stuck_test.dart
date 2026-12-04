import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

/// A carrier whose [openLink] can be held open (a stuck dial, e.g. a socket
/// that died while the app was suspended), to prove that [DshMux.reconnect]
/// supersedes an in-flight attempt and dials fresh instead of waiting it out.
class _GatedCarrier extends DshCarrier {
  final handlers = <String, RpcResult Function(Map<String, Object?> args)>{};
  final links = <_GatedLink>[];
  Completer<void>? openGate;
  int openCalls = 0;

  @override
  String get kind => 'gated';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      handlers[endpoint]?.call(args) ?? const RpcError(DshRemoteException('gateway/not-found', 'missing'));

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    openCalls++;
    final gate = openGate;
    if (gate != null) await gate.future;
    final link = _GatedLink(this);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

class _GatedLink implements DshMuxLink {
  _GatedLink(this.carrier);
  final _GatedCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  bool closed = false;
  int clientIds = 0;

  void item(String streamId, Object? value) => onFrame({'type': 'item', 'streamId': streamId, 'value': value});

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
    this.onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      scheduleMicrotask(() => item(streamId, {'type': 'ready', 'clientId': 'gated-${++clientIds}', 'host': {'home': '/h'}}));
    }
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) async => closed = true;
}

const fastMux = MuxOptions(readyTimeout: Duration(seconds: 3), retryCaps: [Duration(milliseconds: 10)]);

void main() {
  test('reconnect supersedes a stuck in-flight dial and dials fresh', () async {
    final carrier = _GatedCarrier();
    final client = DshClient.withCarrier(carrier, muxOptions: fastMux);
    addTearDown(() => client.close());
    // Start a connect that gets stuck: openGate is held, so the first
    // openLink never returns. Opening a stream triggers _ensureConnecting.
    carrier.openGate = Completer<void>();
    client.mux.open(r'$events', const {});
    await _eventually(() => carrier.openCalls == 1, what: 'the first dial starts');
    // reconnect() must not wait for the stuck dial; it supersedes it.
    client.mux.reconnect();
    // Release the stuck dial. Its link is superseded (closed); a fresh dial
    // has started and reaches ready.
    carrier.openGate!.complete();
    carrier.openGate = null;
    await _eventually(() => client.mux.state == DshConnectionState.connected, what: 'the fresh dial connects');
    final stuck = carrier.links.first;
    final fresh = carrier.links.last;
    expect(identical(stuck, fresh), isFalse, reason: 'a second, fresh dial started');
    expect(stuck.closed, isTrue, reason: 'the superseded stuck dial is closed, not adopted');
    expect(fresh.closed, isFalse, reason: 'the fresh dial is live');
    expect(client.mux.generation, isNotNull);
  });
}

Future<void> _eventually(bool Function() condition, {Duration timeout = const Duration(seconds: 3), String what = 'condition'}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('$what within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
