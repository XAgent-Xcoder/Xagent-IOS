// 二期：Host Live Activity 的 Riverpod 接线。把 [LiveActivityTracker] 接到真实的
// DshClient（调 managedAgent/trackLiveActivity）、RemoteAccount（Server 注册/轮换/
// 结束订阅）、NotifyChannel（hostLive/hostLiveEnd + liveTokens 事件流）上。
// 一期（本地宠物状态）由 liveActivityBridgeProvider 驱动，本 provider 只管
// managed（Codex/ACP）会话的 Host 卡。两者不冲突：Swift 侧 applyLivePush 在
// hostTracked 时拦截同一会话的本地推送。

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode, kReleaseMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/relay/dsh_remote_backend.dart';
import '../notify/host_live_activity.dart';
import 'apns_registration_state.dart';
import 'chat_state.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'notify_state.dart';
import 'sessions_state.dart';

// Temporary diagnostics: remove [LA-DBG] in the commit fixing the device-confirmed cause.
void _liveTrace(String event) {
  if (kDebugMode) debugPrint('[LA-DBG] $event');
}

Future<LiveSnapshot> _traceTrack(DshClient client, String sid) async {
  _liveTrace('track.begin sid=$sid');
  try {
    final snapshot = await trackLiveActivity(client, sid);
    _liveTrace('track.ok sid=$sid run=${snapshot.runRef} state=${snapshot.state} rev=${snapshot.revision}');
    return snapshot;
  } catch (error) {
    _liveTrace('track.failed sid=$sid error=${error is DshRemoteException ? error.code : error.runtimeType}');
    rethrow;
  }
}

/// 二期跟踪器。Notifier 持有 tracker 让它跨 provider 重建存活；tracker 内部的
/// _stopped/_activeRunRef 管理生命周期。
class HostLiveActivityController extends Notifier<void> {
  LiveActivityTracker? _tracker;
  String? _startedSessionId;
  String? _startedHost;

  /// The session the tracker is bound to (null when nothing is tracked).
  String? get currentSessionId => _startedSessionId;

  /// The live tracker, for the bridge's sticky peek. Null when nothing is
  /// tracked.
  LiveActivityTracker? get currentTracker => _tracker;

  @override
  void build() {

    // 监听会话切换：粘性换卡。切走时不立即 stop（那会丢 A 的活动卡）；由 bridge
    // 对 B 发一次快照查询（peek），仅当 B 有活跃轮次且异步返回时用户仍停在 B，才
    // 停 A 建 B 的新卡；否则保留 A。详见 [_maybeStart] 的 peek 分支。
    ref.onDispose(() {
      _stopCurrent();
    });
  }

  /// 前台发起/查看 managed 会话时，由 UI 或会话切换触发。
  /// 同一 Host+会话重连时复用现有 tracker（不重发 /end，不重建），只重新取快照校正卡；
  /// 不同 Host 或不同会话才停止旧 tracker 并 /end。tracker 已停止（reconcile 报
  /// MANAGED_TURN_NOT_ACTIVE）时不视为可复用——清掉旧实例，建一个新的。
  /// 每次查询用调用方传入的当前 client（重连后 client 换了一个实例，旧闭包绑定的
  /// client 可能已断开）。异步结果处理前核对 tracker 是否仍是当前实例，
  /// 防止旧请求回来时清掉新订阅。
  /// 快照成功后才记录"该会话已在跟踪"；快照失败（无活跃轮次）时不记录，
  /// 后续该会话开始新一轮后能重新触发。
  ///
  /// [preFetched] 粘性换卡：bridge 已经 peek 出 B 的活跃快照，直接用它建卡，
  /// 不再重查一次。
  Future<void> start(
    String sessionId,
    String hostEncode,
    DshClient client,
    remote.RemoteAccount account, {
    LiveSnapshot? preFetched,
  }) async {
    final reusing = _tracker != null &&
        _tracker!.isTracking &&
        _startedSessionId == sessionId &&
        _startedHost == hostEncode;
    if (reusing) {
      // 同一 Host+会话重连：复用 tracker，用当前 client 重新取快照校正卡（不 stop、不 /end）。
      final tracker = _tracker!;
      await tracker.reconcile(client: client);
      if (identical(_tracker, tracker) && !tracker.isTracking) _stopCurrent();
      return;
    }
    _stopCurrent();
    final channel = ref.read(notifyChannelProvider);
    final tracker = LiveActivityTracker(
      fetchSnapshot: (sid) => _traceTrack(client, sid),
      fetchWithClient: _traceTrack,
      hostLive: ({required String host, required String sessionId, required LiveSnapshot snapshot}) {
        unawaited(channel.hostLive(
          host: host,
          sessionId: sessionId,
          runRef: snapshot.runRef,
          state: snapshot.state,
          revision: snapshot.revision,
          occurredAt: snapshot.occurredAt,
          sinceMs: snapshot.sinceMs ?? 0,
        ));
      },
      hostLiveEnd: () {
        unawaited(channel.hostLiveEnd());
      },
      registerToken: (runRef, activityId, token) async {
        var stage = 'account';
        try {
          final bearer = await account.accessToken();
          stage = 'register';
          _liveTrace('register.begin run=$runRef activity=$activityId');
          await account.api.liveActivityRegister(
            bearer,
            runRef: runRef,
            activityId: activityId,
            pushToken: token,
            environment: kReleaseMode ? 'production' : 'development',
          );
          await channel.ackLiveToken(runRef, activityId, token);
          _liveTrace('register.ok run=$runRef activity=$activityId');
        } catch (error) {
          final detail = error is remote.RemoteApiException
              ? '${error.code} http=${error.status}'
              : error.runtimeType.toString();
          _liveTrace('$stage.failed run=$runRef activity=$activityId error=$detail');
          rethrow;
        }
      },
      endSubscription: (runRef, activityId, reason) async {
        final bearer = await account.accessToken();
        await account.api.liveActivityEnd(bearer, runRef: runRef, activityId: activityId, reason: reason);
      },
      tokenStream: channel.liveTokens.map((m) {
        _liveTrace('token.dart run=${m['runRef']} activity=${m['activityId']} tracked=${_tracker?.activeRunRef}');
        return (m['runRef']!, m['activityId']!, m['token']!);
      }),
    );
    _tracker = tracker;
    final started = await tracker.start(host: hostEncode, sessionId: sessionId, client: client, preFetched: preFetched);
    // 异步等待期间可能已有新的 tracker 被创建（第二次 _maybeStart），旧结果不能覆盖新订阅。
    if (!identical(_tracker, tracker)) return;
    if (!started) {
      _stopCurrent();
    } else {
      _startedSessionId = sessionId;
      _startedHost = hostEncode;
    }
  }

  void _stopCurrent() {
    _tracker?.stop();
    _tracker = null;
    _startedSessionId = null;
    _startedHost = null;
  }
}

final hostLiveActivityProvider =
    NotifierProvider<HostLiveActivityController, void>(HostLiveActivityController.new);

/// 二期自动启动要跟踪的会话：当前打开的是 relay 连接下的会话且有一轮在跑时，
/// 返回该 sessionId；否则 null。
///
/// 它同时覆盖两个实际入口：
/// 1. 打开一轮已经在跑的任务——currentSessionProvider 变化时重新求值，新会话的
///    running 为 true 时返回该会话。
/// 2. 先打开空闲会话、再发送第一条消息——同一会话的 chatProvider.running 从
///    false 变 true 时重新求值，返回该会话。
///
/// 不再用 managedSessionProvider 拦截：真正的原生 DSH 会话永远不带
/// managedAgent 投影，旧过滤会把它们挡在二期 APNs 锁屏推送路径外。改为以
/// chatProvider.running（本地快速判断）为准；running 为真的会话交给
/// [_maybeStart]，由它调 Host 的 liveActivity/track 查权威快照（没有活跃轮次时
/// Host 回 TURN_NOT_ACTIVE，跟踪器据此不记录"已启动"，下一轮开始时这里再次变化
/// 并能重新触发）。
final currentRunningRelayProvider = Provider<String?>((ref) {
  final session = ref.watch(currentSessionProvider);
  if (session == null) return null;
  final connection = ref.watch(activeConnectionProvider).value;
  if (connection == null || connection.isLocal) return null;
  return ref.watch(chatProvider(session).select((s) => s.running)) ? session : null;
});

/// 二期自动启动：监听 currentRunningRelayProvider（覆盖打开已跑任务与空闲会话
/// 发第一条消息两个入口）与连接建立（连接晚于页面就绪时补触发）。回前台的校正由
/// controller 的 appForegroundProvider 监听走 tracker.reconcile，这里不再重复。
final hostLiveActivityBridgeProvider = Provider<void>((ref) {
  // 横幅通知的推送地址登记与灵动岛无关，但挂载入口相同，随这里一并激活。
  ref.listen(iosApnsRegistrationProvider, (_, _) {});
  // Serialize queries; retain a genuine new running edge even if the prior
  // turn's query is still in flight. Repeated connection notifications with
  // the same client do not enqueue another query.
  var generation = 0;
  (String, DshClient?, int)? active;
  (String, DshClient?, int)? pending;
  Future<void> schedule(String? session) async {
    if (session == null) return;
    final key = (session, ref.read(activeConnectionProvider).value?.client, generation);
    if (active == key) return;
    pending = key;
    if (active != null) return;
    try {
      while (ref.mounted && pending != null) {
        final next = pending!;
        active = next;
        pending = null;
        try {
          await _maybeStart(ref, next.$1);
        } catch (error) {
          _liveTrace('track.unavailable sid=${next.$1} error=${error.runtimeType}');
        }
      }
    } finally {
      active = null;
    }
  }

  ref.listen(currentRunningRelayProvider, (previous, next) {
    _liveTrace('candidate prev=$previous next=$next');
    generation++;
    if (next == null) {
      pending = null;
    } else {
      unawaited(schedule(next));
    }
  }, fireImmediately: true);
  ref.listen(activeConnectionProvider, (previous, next) {
    if (previous?.value?.client == null || identical(previous?.value?.client, next.value?.client)) return;
    unawaited(schedule(ref.read(currentRunningRelayProvider)));
  });
  ref.listen(appForegroundProvider, (_, foreground) {
    if (foreground) {
      unawaited(schedule(ref.read(currentRunningRelayProvider) ??
          ref.read(hostLiveActivityProvider.notifier).currentSessionId));
    }
  });
  // 用户查看了本轮终态：点灵动岛深链进来、点横幅进来、或已在 App 内看着该会话。
  // 此时不等 Server 的延迟 end 推送，本地立即结束卡，展示窗口到此为止。终态判断以
  // Swift 读出的系统侧真实卡状态为准（任务在后台完成时 Dart 的跟踪标志是过期的）。
  // 只看"正被跟踪的会话"——别的会话的卡不受影响；非终态（还在跑）不动卡。
  ref.listen(viewedChatProvider, (_, viewed) {
    if (viewed == null) return;
    final trackedSid = ref.read(hostLiveActivityProvider.notifier).currentSessionId;
    if (trackedSid == null || viewed.sessionId != trackedSid) return;
    unawaited(_dismissTerminalCard(ref, viewed.sessionId));
  });
});

/// 读 Swift 侧当前卡的真实状态；是终态就 end 卡。非终态或无卡不动。
Future<void> _dismissTerminalCard(Ref ref, String sessionId) async {
  final channel = ref.read(notifyChannelProvider);
  final state = await channel.cardState();
  if (!ref.mounted) return;
  // 读状态期间可能已切走或换轮：再核一次仍在看同一会话、仍被同一会话跟踪。
  final viewed = ref.read(viewedChatProvider);
  if (viewed?.sessionId != sessionId) return;
  if (ref.read(hostLiveActivityProvider.notifier).currentSessionId != sessionId) return;
  if (state != 'done' && state != 'failed' && state != 'stopped' && state != 'ended') return;
  await channel.dismissLiveCard();
}

/// 条件满足时启动跟踪器：前台 + relay 会话 + 连接可用 + live 开关开。
///
/// 粘性换卡：若正在跟踪的会话 A 与现在要跟踪的会话 B 不同，先对 B 做一次只读探查
/// （peek）。仅当 B 有活跃非终态轮次、异步返回时用户仍停在 B，才停 A 并用探查快照
/// 建 B 的新卡。B 是空闲历史会话、查询报无活跃轮次，或用户在探查期间已切到 C，则
/// 保留 A 的活动卡（不撤卡）。已在跟踪 B 时（同会话重连）直接复用/校正。
Future<void> _maybeStart(Ref ref, String sessionId) async {
  final prefs = ref.read(notifyPrefsProvider);
  if (!(prefs.enabled && prefs.live)) {
    _liveTrace('skip.preferences sid=$sessionId');
    return;
  }
  if (!ref.read(appForegroundProvider)) {
    _liveTrace('skip.background sid=$sessionId');
    return;
  }
  final connection = ref.read(activeConnectionProvider).value;
  if (connection == null || connection.isLocal) {
    _liveTrace('skip.connection sid=$sessionId');
    return;
  }
  // Server 注册/轮换/结束订阅要账号 bearer。relayBackendProvider 生产上恒为
  // DshRemoteRelayBackend（带 account）；测试或非 relay 后端没有账号，直接跳过。
  final backend = ref.read(relayBackendProvider);
  final account = backend is DshRemoteRelayBackend ? backend.account : null;
  if (account == null) {
    _liveTrace('skip.account sid=$sessionId');
    return;
  }
  final notifier = ref.read(hostLiveActivityProvider.notifier);
  final tracker = notifier.currentTracker;
  if (notifier.currentSessionId != sessionId && tracker != null &&
      tracker.isTracking && !tracker.activeRunRefIsTerminal) {
    final snapshot = await tracker.peek(sessionId, client: connection.client);
    // 异步期间用户已切到 C（或已撤卡）：继续保留 A 的卡。
    if (!ref.mounted || ref.read(currentSessionProvider) != sessionId ||
        !identical(ref.read(activeConnectionProvider).value?.client, connection.client)) {
      return;
    }
    if (snapshot == null || snapshot.isTerminal) return; // B 无活跃轮次：保留 A。
    // B 确认有活跃轮次且用户仍停在 B：用探查快照建 B 的新卡（先停 A）。
    await notifier.start(
      sessionId,
      ref.read(activeHostProvider).encode(),
      connection.client,
      account,
      preFetched: snapshot,
    );
    return;
  }
  await notifier.start(
    sessionId,
    ref.read(activeHostProvider).encode(),
    connection.client,
    account,
  );
}
