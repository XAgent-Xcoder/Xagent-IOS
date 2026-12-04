// 二期：Host Live Activity 主链路（协议 docs/design/ios-live-activity-protocol.md §3.0）。
// 一期（本地宠物状态）由 liveActivityOf / livePushProvider 驱动；二期用 Host 返回的
// runRef 建卡，经 APNs 由 Server 驱动后续状态。本文件只做前台发起/查看 managed 会话
// 时的 trackLiveActivity 调用、建卡、token 注册与终态/切走清理，不轮询宠物状态。
//
// 依赖注入为闭包/流，使其在无原生侧（widget 测试、桌面）下可测；生产接线在
// hostLiveActivityProvider（本文件末尾）。

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

/// 一轮 Host 快照（协议 §3.0 返回）。runRef 是 Host 分配的 UUID，与一期的
/// host|sid|sinceMs 拼法不同；state 用线上 7 态枚举。
class LiveSnapshot {
  const LiveSnapshot({
    required this.runRef,
    required this.state,
    required this.revision,
    required this.occurredAt,
    this.sinceMs,
    this.source,
  });

  final String runRef;
  final String state;
  final int revision;
  final int occurredAt;
  final int? sinceMs;

  /// The Host's `liveActivitySource` for this run ('dsh', 'claude', 'codex').
  /// Older Hosts (the managedAgent/trackLiveActivity path) do not report it.
  final String? source;

  /// done / failed / stopped / ended：终态。Server 据此推送终态卡 + 延迟 end。
  bool get isTerminal =>
      state == 'done' || state == 'failed' || state == 'stopped' || state == 'ended';

  @override
  String toString() => 'LiveSnapshot($runRef $state rev=$revision)';
}

/// 本轮已结束、runRef 已轮换（协议 §3.0 的 TURN_CHANGED）。调用方应重解析当前轮次。
final class TurnChangedException implements Exception {
  const TurnChangedException();
  @override
  String toString() => 'TurnChangedException';
}

/// Host `liveActivity/track`（统一入口，覆盖原生 DSH / Claude Code / Codex），
/// 旧 Host 回退到 `managedAgent/trackLiveActivity`。device id 由 Host 从已认证连接
/// 上下文解析，永不出现在请求体。`TURN_CHANGED` 抛 [TurnChangedException]；
/// 无活跃轮次的 `TURN_NOT_ACTIVE`（新）/ `MANAGED_TURN_NOT_ACTIVE`（旧）由
/// [LiveActivityTracker._resolve] 识别并解除跟踪，这里原样抛出。
Future<LiveSnapshot> trackLiveActivity(DshClient client, String sessionId) async {
  final request = {'request': {'sessionId': sessionId}};
  Object? value;
  try {
    value = await client.rpc.call('liveActivity/track', request);
  } on DshRemoteException catch (error) {
    if (error.code == 'TURN_CHANGED') throw const TurnChangedException();
    // An older Host that lacks the unified endpoint refuses it; fall back to
    // the managedAgent path and preserve its error semantics.
    if (!_isMethodMissing(error)) rethrow;
    try {
      value = await client.rpc.call('managedAgent/trackLiveActivity', request);
    } on DshRemoteException catch (fallbackError) {
      if (fallbackError.code == 'TURN_CHANGED') throw const TurnChangedException();
      rethrow;
    }
  }
  return _parseSnapshot(value, 'liveActivity/track');
}

/// The endpoint is refused because the Host does not implement it (an older
/// plugin): fall back to the managedAgent path rather than surfacing the
/// refusal as a live-activity failure.
bool _isMethodMissing(DshRemoteException error) {
  final code = error.code;
  return code == 'METHOD_NOT_ALLOWED' ||
      code == 'METHOD_NOT_FOUND' ||
      code == 'gateway/method-not-found' ||
      code == 'gateway/not-found';
}

LiveSnapshot _parseSnapshot(Object? value, String endpoint) {
  final map = value is Map ? value : const <Object?, Object?>{};
  final runRef = map['runRef'] is String ? map['runRef'] as String : null;
  final state = map['state'] is String ? map['state'] as String : null;
  if (runRef == null || runRef.isEmpty || state == null || state.isEmpty) {
    throw DshProtocolException('$endpoint returned no snapshot');
  }
  return LiveSnapshot(
    runRef: runRef,
    state: state,
    revision: (map['revision'] as num?)?.toInt() ?? 0,
    occurredAt: (map['occurredAt'] as num?)?.toInt() ?? 0,
    sinceMs: (map['sinceMs'] as num?)?.toInt(),
    source: map['source'] is String ? map['source'] as String : null,
  );
}

/// 二期状态机：前台发起/查看 managed 会话时取快照建卡、注册 token、切走/解除跟踪时清理。
/// 同一轮更新同一张卡（Swift 按 runRef 判 update vs create）；换轮后上一轮迟到的终态
/// 不会改写新卡（Swift 的 revision 乱序保护 + token 归属）。本类只负责取快照与清理，
/// 卡的实际结束由 Server 的 APNs 终态/延迟 end 推送驱动（协议 §4），不在本地 end。
class LiveActivityTracker {
  LiveActivityTracker({
    required Future<LiveSnapshot> Function(String sessionId) fetchSnapshot,
    Future<LiveSnapshot> Function(DshClient client, String sessionId)? fetchWithClient,
    required void Function({required String host, required String sessionId, required LiveSnapshot snapshot}) hostLive,
    required void Function() hostLiveEnd,
    required Future<void> Function(String runRef, String activityId, String token) registerToken,
    required Future<void> Function(String runRef, String activityId, String reason) endSubscription,
    Stream<(String runRef, String activityId, String token)>? tokenStream,
  }) : _fetchSnapshot = fetchSnapshot,
       _fetchWithClient = fetchWithClient,
       _hostLive = hostLive,
       _hostLiveEnd = hostLiveEnd,
       _registerToken = registerToken,
       _endSubscription = endSubscription,
       _tokenStream = tokenStream;

  final Future<LiveSnapshot> Function(String sessionId) _fetchSnapshot;
  /// 按当前连接取快照。重连后 client 换了一个实例时走这里，不沿用首次连接绑定的 client。
  final Future<LiveSnapshot> Function(DshClient client, String sessionId)? _fetchWithClient;
  final void Function({required String host, required String sessionId, required LiveSnapshot snapshot}) _hostLive;
  final void Function() _hostLiveEnd;
  final Future<void> Function(String runRef, String activityId, String token) _registerToken;
  final Future<void> Function(String runRef, String activityId, String reason) _endSubscription;
  final Stream<(String runRef, String activityId, String token)>? _tokenStream;

  String? _activeRunRef;
  String? _sessionId;
  String? _host;
  /// Whether the bound run reached a terminal state (done/failed/stopped/ended).
  /// The sticky card-switch only keeps A's card when A is still active; a
  /// terminal A is about to be ended by the Server's delayed push, so B may take
  /// its place.
  bool _activeTerminal = false;
  /// 当前轮次最近一次收到的真实 activityId（ActivityKit 系统 ID），供切走时 /end。
  String? _activeActivityId;
  /// 最近一次收到的 token 三元组，注册失败时暂存，reconcile/start 时补登。
  (String, String, String)? _pendingToken;
  StreamSubscription? _tokens;
  bool _stopped = false;

  /// 当前被跟踪的 runRef；null 表示没有活动跟踪（未建卡或已解除）。
  String? get activeRunRef => _activeRunRef;

  /// The bound run reached a terminal state (done/failed/stopped/ended). The
  /// sticky card-switch keeps A's card only while A is still active.
  bool get activeRunRefIsTerminal => _activeTerminal;

  bool get _isCurrent => _sessionId != null && _stopped == false;

  /// 正在跟踪（建卡成功且未 stop / untrack）。已停止或未建卡时 false——控制器
  /// 据此判断能否复用同一个 tracker（同 Host+会话重连走 reconcile，换轮/结束则
  /// 建一个新 tracker）。
  bool get isTracking => _isCurrent && _activeRunRef != null;

  /// 取快照。遇 TURN_CHANGED 重解析一次（Host 登记许可期间可能换轮）；两次都换轮则
  /// 抛出让调用方知道。本轮已结束（无活跃轮次：新 Host 的 `TURN_NOT_ACTIVE` 或旧
  /// Host 的 `MANAGED_TURN_NOT_ACTIVE`）时解除跟踪并返回 null——重试路径也走
  /// [_resolve]，所以重试中报出的无活跃轮次同样被正确解除，不会以裸异常泄漏出去。
  ///
  /// [peek] 为真时（粘性换卡的只读探查）：不触发 [_untrack]（避免提前拆掉 A 的卡），
  /// 也不抛 TURN_CHANGED，只返回快照或 null。
  ///
  /// [client] 非 null 时优先用 [_fetchWithClient]（重连后换了 client 实例）；否则用
  /// 绑定到首次连接的 [_fetchSnapshot]。没有 client 时沿用原连接，行为不变。
  Future<LiveSnapshot?> _resolve(String sessionId, {required bool reResolve, DshClient? client, bool peek = false}) async {
    Future<LiveSnapshot> doFetch() async => client != null && _fetchWithClient != null
        ? _fetchWithClient!(client, sessionId)
        : _fetchSnapshot(sessionId);
    try {
      return await doFetch();
    } on TurnChangedException {
      // TURN_CHANGED：Host 在登记许可期间换了轮次。重试一次（不再重试，避免无限循环）。
      // 重试也走 [_resolve]，所以重试中报出的无活跃轮次同样被解除，不裸抛。
      if (!reResolve) rethrow;
      return _resolve(sessionId, reResolve: false, client: client, peek: peek);
    } on DshRemoteException catch (error) {
      if (error.code == 'TURN_NOT_ACTIVE' || error.code == 'MANAGED_TURN_NOT_ACTIVE') {
        if (!peek) _untrack(); // 本轮已结束：卡由 Server 延迟 end 展示，这里恢复本地推送。
        return null;
      }
      rethrow;
    }
  }

  /// 粘性换卡的只读探查：只查 B 的快照、不建卡、不拆 A。返回 null 表示 B 无活跃
  /// 轮次或本轮已结束；非 null 表示有可跟踪的轮次（可能已是终态，由调用方判断）。
  Future<LiveSnapshot?> peek(String sessionId, {DshClient? client}) =>
      _resolve(sessionId, reResolve: true, client: client, peek: true);

  /// 前台发起/查看一轮 managed 会话。取快照建卡，开始监听 token 注册。
  /// 无论是否终态都先监听 token 再建卡：首帧即 done 的新卡也要注册 token，
  /// Server 才有地址做延迟 end 推送，这张卡才能按时结束（协议 §4）。
  ///
  /// [client] 非 null 时用 [_fetchWithClient] 取快照（重连后换了 client 实例）；
  /// 否则用绑定到首次连接的 [_fetchSnapshot]。
  ///
  /// [preFetched] 粘性换卡的探查快照：bridge 已经查过这个会话的快照（peek），
  /// 直接用它建卡，不再重查一次。
  Future<bool> start({
    required String host,
    required String sessionId,
    DshClient? client,
    LiveSnapshot? preFetched,
  }) async {
    _sessionId = sessionId;
    _host = host;
    _stopped = false;
    _activeRunRef = null;
    _activeActivityId = null;
    final LiveSnapshot? snapshot;
    if (preFetched != null) {
      snapshot = preFetched;
    } else {
      snapshot = await _resolve(sessionId, reResolve: true, client: client);
    }
    if (!_isCurrent || snapshot == null) return false;
    _activeRunRef = snapshot.runRef;
    _activeTerminal = snapshot.isTerminal;
    _listenTokens(); // 建卡前先接好 token 监听：首帧就是 done 的卡也要注册 token。
    _hostLive(host: host, sessionId: sessionId, snapshot: snapshot);
    _registerPendingToken();
    return true;
  }

  /// 回前台校正：重取快照。轮次仍在 → 更新原卡（同 runRef）或换卡（新 runRef）；
  /// 轮次已结束（Host 已清 capture）→ 解除跟踪（卡由 Server 延迟 end 结束）。
  /// 已停止（切走）或尚未建卡时不重取。
  ///
  /// 换轮时只取消旧 token 订阅再重新订阅：每个 tracker 只应有一条 token 监听，
  /// 旧订阅保留会让迟到的旧轮 token 仍被旧闭包捕获并注册到当前轮。
  ///
  /// [client] 非 null 时用 [_fetchWithClient] 取快照（重连后换了 client 实例）；
  /// 否则用绑定到首次连接的 [_fetchSnapshot]。回前台校正不传 client——连接没变，
  /// 沿用原连接即可。
  Future<void> reconcile({DshClient? client}) async {
    final sessionId = _sessionId;
    final host = _host;
    if (!isTracking || sessionId == null || host == null) return;
    final snapshot = await _resolve(sessionId, reResolve: true, client: client);
    if (!_isCurrent || snapshot == null) return;
    if (snapshot.runRef != _activeRunRef) {
      // 换轮：结束旧卡再建卡（Swift 侧 end 旧 + create 新），更新 activeRunRef。
      _hostLiveEnd();
      _activeRunRef = snapshot.runRef;
      _activeActivityId = null;
      _pendingToken = null;
      _hostLive(host: host, sessionId: sessionId, snapshot: snapshot);
      if (!snapshot.isTerminal) _listenTokens(); // 换到非终态才重新订阅 token。
    } else {
      _hostLive(host: host, sessionId: sessionId, snapshot: snapshot);
    }
    _activeTerminal = snapshot.isTerminal; // keep the sticky-switch guard current.
    _registerPendingToken(); // 回前台：补登之前注册失败的 token。
  }

  /// 切走该会话：解除跟踪、恢复本地推送，并按 Server 契约清掉本设备的订阅
  /// （reason `dismissed`，只删本 runRef+activityId 的绑定，不影响多设备/其它 Host）。
  /// Host 连接断开时不调用——卡保持订阅，Server 重连补报后继续更新。
  void stop() {
    final runRef = _activeRunRef;
    final activityId = _activeActivityId;
    _untrack();
    if (runRef != null && activityId != null) {
      unawaited(_endSubscription(runRef, activityId, 'dismissed').catchError((_) {}));
    }
  }

  void _untrack() {
    _stopped = true;
    _activeRunRef = null;
    _sessionId = null;
    _host = null;
    _activeActivityId = null;
    _pendingToken = null;
    _hostLiveEnd();
    unawaited(_tokens?.cancel());
    _tokens = null;
  }

  void _listenTokens() {
    final stream = _tokenStream;
    if (stream == null) return;
    // 换轮重订阅：先取消旧订阅，否则每次 reconcile 换轮都会再叠加一条监听，
    // 旧闭包仍读当前 _activeRunRef 会重复触发注册（虽然 _pendingToken 守卫保证
    // 同一 token 只登记一次，但多余的订阅是泄漏）。
    unawaited(_tokens?.cancel());
    _tokens = null;
    _tokens = stream.listen((event) {
      final (runRef, activityId, token) = event;
      // 只注册当前跟踪的轮次；其它轮次（多设备或换轮残留）的 token 不挂到本订阅。
      if (runRef != _activeRunRef) return;
      _activeActivityId = activityId;
      _pendingToken = (runRef, activityId, token);
      _registerPendingToken();
    });
  }

  /// 补登暂存的 token。注册失败时 _pendingToken 保留，下次 start/reconcile 再试。
  /// 注册成功后清除。换轮（runRef 变化）时由 _pendingToken = null 清掉。
  void _registerPendingToken() {
    final pending = _pendingToken;
    if (pending == null) return;
    final (runRef, activityId, token) = pending;
    if (runRef != _activeRunRef) return; // 轮次已变，不再补登旧轮 token。
    unawaited(
      _registerToken(runRef, activityId, token).then((_) {
        // 注册成功：仅当暂存的就是这一条时才清除（期间可能已有更新的 token 覆盖）。
        if (identical(_pendingToken, pending)) _pendingToken = null;
      }).catchError((_) {
        // 注册失败：保留 _pendingToken，下次 start/reconcile 补登。
      }),
    );
  }
}
