// 二期 Dart 跟踪器回归：token 监听时机与归属（协议 §3.0 / §4）。
// 审核两条：① 首帧就是 done 的新卡也要注册 token（Server 才有地址做延迟 end）；
// ② B 建卡后 A 的 token 才到，A 的 token 不注册到 B（token 归属）。
// LiveActivityTracker 是纯 DI 构造，不需要假 DshClient / RemoteAccount。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/notify/host_live_activity.dart';

void main() {
  test('首帧就是 done：token 仍注册给 Server（延迟 end 推送的地址）', () async {
    final controller = StreamController<(String, String, String)>.broadcast();
    final registered = <(String, String, String)>[];

    // fetchSnapshot 返回首帧即 done 的快照（任务在手机上打开前就完成了）。
    final tracker = LiveActivityTracker(
      fetchSnapshot: (sid) async => const LiveSnapshot(
        runRef: 'run-done',
        state: 'done',
        revision: 1,
        occurredAt: 1700000000000,
        sinceMs: 30000,
      ),
      hostLive: ({required String host, required String sessionId, required LiveSnapshot snapshot}) {},
      hostLiveEnd: () {},
      registerToken: (runRef, activityId, token) async {
        registered.add((runRef, activityId, token));
      },
      endSubscription: (runRef, activityId, reason) async {},
      tokenStream: controller.stream,
    );

    final ok = await tracker.start(host: 'relay:abc', sessionId: 's1');
    expect(ok, isTrue, reason: '拿到快照建卡');
    expect(tracker.activeRunRef, 'run-done');

    // 系统异步交付 push token。即使快照是终态，token 也必须注册——否则
    // Server 没有这张卡的地址，发不了延迟 end 推送，卡片永远挂在锁屏上。
    controller.add(('run-done', 'act-1', 'tok-1'));
    await Future<void>.delayed(Duration.zero); // 让 microtask 跑完

    expect(registered, hasLength(1));
    expect(registered[0].$1, 'run-done');
    expect(registered[0].$2, 'act-1');
    expect(registered[0].$3, 'tok-1');

    tracker.stop();
    await controller.close();
  });

  test('B 建卡后 A 的 token 才到：A 的 token 不注册到 B（token 归属）', () async {
    final controller = StreamController<(String, String, String)>.broadcast();
    final registered = <(String, String, String)>[];

    final tracker = LiveActivityTracker(
      fetchSnapshot: (sid) async => const LiveSnapshot(
        runRef: 'run-b',
        state: 'running',
        revision: 1,
        occurredAt: 1700000005000,
        sinceMs: 0,
      ),
      hostLive: ({required String host, required String sessionId, required LiveSnapshot snapshot}) {},
      hostLiveEnd: () {},
      registerToken: (runRef, activityId, token) async {
        registered.add((runRef, activityId, token));
      },
      endSubscription: (runRef, activityId, reason) async {},
      tokenStream: controller.stream,
    );

    final ok = await tracker.start(host: 'relay:abc', sessionId: 's1');
    expect(ok, isTrue);
    expect(tracker.activeRunRef, 'run-b');

    // A 的 token 在 B 建卡后才到系统（A 的 Activity.request 晚于 B 的 token 交付）。
    // _listenTokens 里 runRef != _activeRunRef 的守卫必须挡住它。
    controller.add(('run-a', 'act-a', 'tok-a'));
    await Future<void>.delayed(Duration.zero);

    // A 的 token 没有注册。
    expect(registered, isEmpty, reason: 'A 的 token 不应注册到 B 的跟踪上');
    expect(tracker.activeRunRef, 'run-b', reason: 'B 的跟踪不受 A 的 token 影响');

    // B 自己的 token 到了，要正常注册。
    controller.add(('run-b', 'act-b', 'tok-b'));
    await Future<void>.delayed(Duration.zero);
    expect(registered, hasLength(1));
    expect(registered[0].$1, 'run-b');

    tracker.stop();
    await controller.close();
  });
}
