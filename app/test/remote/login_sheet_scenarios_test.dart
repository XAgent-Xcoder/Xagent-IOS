// 登录页容器（LoginSheet）的四场景行为（评审裁定）：
//   ① 成功：状态立即切已登录，不等 listHosts
//   ② 用户关页：cancelLogin，不写"已取消"错误
//   ③ 呈现失败：立即结束并允许重试，不傻等轮询
//   ④ 上一轮迟到的 close 不影响下一轮登录（呈现 id 配对）
//
// 控制器通过 loginSheetProvider（isIosProvider 为真时）调用 sheet.show，
// 并订阅 sheet.closed 按呈现 id 配对。测试注入可编程假 sheet。

import 'dart:async';

import 'package:xagent/remote/secret_store.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:xagent/state/login_sheet.dart';
import 'package:xagent/state/platform_state.dart' show isIosProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_relay.dart';
import 'support/wait.dart' as w;

final _user = RelayUser(id: 'u1', displayName: '测试账号');

/// 可编程假 sheet：show 的成败由测试控制，closed 由测试在任意时刻 emit。
class FakeSheet implements LoginSheet {
  String? _currentId;
  String? _prevId;
  int _idSeq = 0;

  /// show 返回 false 模拟原生 present 失败（无 window scene 等）。
  bool showFails = false;

  @override
  Future<String?> show(Uri url) async {
    if (showFails) return null;
    _idSeq++;
    _prevId = _currentId; // 上一轮的 id，供 closeStale 发"迟到的旧 close"
    return _currentId = 'sheet-$_idSeq';
  }

  StreamController<String>? _closed;
  @override
  Stream<String> get closed {
    _closed ??= StreamController<String>.broadcast();
    return _closed!.stream;
  }

  /// 模拟用户下滑关掉当前授权页：emit 当前呈现 id。
  void closeCurrent() {
    final id = _currentId;
    if (id != null) _closed!.add(id);
  }

  /// 模拟一次"旧登录"的迟到 close（与当前呈现 id 不同）。
  void closeStale(String staleId) => _closed!.add(staleId);

  /// 发上一轮的真实 id（迟到的旧 close）。
  void closePrev() {
    final id = _prevId;
    if (id != null) _closed!.add(id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  (ProviderContainer, FakeSheet) harness(FakeRelayBackend relay) {
    final sheet = FakeSheet();
    final c = ProviderContainer(overrides: [
      secretStoreProvider.overrideWithValue(MemorySecretStore()),
      relayBackendProvider.overrideWithValue(relay),
      loginSheetProvider.overrideWithValue(sheet),
      // 走 iOS sheet 路径，而不是 urlOpener 回落。
      isIosProvider.overrideWithValue(true),
    ]);
    addTearDown(c.dispose);
    return (c, sheet);
  }

  test('① 成功：登录完成时立即切到已登录，不等主机列表', () async {
    final relay = FakeRelayBackend();
    final (c, sheet) = harness(relay);
    final notifier = c.read(relayAccountProvider.notifier);
    final f = notifier.startDeviceLogin();
    await w.until(c, relayAccountProvider, (s) => s.value?.loginUrl != null, what: '授权页打开');
    // 模拟轮询到登录成功（设备凭据交换完成）。
    relay.pendingDeviceLogin!.complete(_user);
    await f;
    // 状态立即是已登录——不阻塞在 listHosts。
    expect(c.read(relayAccountProvider).value!.user!.id, _user.id,
        reason: '成功时立即写 user，不等 hosts 刷新');
    expect(c.read(relayAccountProvider).value!.loggingIn, isFalse);
  });

  test('② 用户关页：cancelLogin，不写"已取消"错误', () async {
    final relay = FakeRelayBackend();
    final (c, sheet) = harness(relay);
    final notifier = c.read(relayAccountProvider.notifier);
    unawaited(notifier.startDeviceLogin());
    await w.until(c, relayAccountProvider, (s) => s.value?.loginUrl != null, what: '授权页打开');
    // 用户下滑系统授权页。
    sheet.closeCurrent();
    await w.until(c, relayAccountProvider, (s) => s.value!.loggingIn == false, what: '回到未登录');
    final state = c.read(relayAccountProvider).value!;
    expect(state.user, isNull, reason: '取消后仍是未登录');
    expect(state.error, isNull,
        reason: '用户主动关页是取消，不是登录失败，不弹错误');
  });

  test('③ 呈现失败：立即结束并允许重试，不傻等轮询', () async {
    final relay = FakeRelayBackend();
    final (c, sheet) = harness(relay);
    sheet.showFails = true; // 原生 present 失败
    final notifier = c.read(relayAccountProvider.notifier);
    unawaited(notifier.startDeviceLogin());
    await w.until(c, relayAccountProvider, (s) => s.value?.error != null, what: '呈现失败报错');
    final state = c.read(relayAccountProvider).value!;
    expect(state.loggingIn, isFalse, reason: '呈现失败立即结束 loading');
    // 允许重试：再次 startDeviceLogin 不返回（旧代码会因 loggingIn 仍为 true 而直接 return）。
    sheet.showFails = false; // 这次能呈现了
    unawaited(notifier.startDeviceLogin());
    await w.until(c, relayAccountProvider, (s) => s.value?.loginUrl != null, what: '重试后授权页打开');
    expect(c.read(relayAccountProvider).value!.loginUrl, isNotNull);
  });

  test('④ 上一轮的迟到 close 不影响下一轮登录', () async {
    final relay = FakeRelayBackend();
    final (c, sheet) = harness(relay);
    final notifier = c.read(relayAccountProvider.notifier);
    // 第一轮登录：用户取消。
    unawaited(notifier.startDeviceLogin());
    await w.until(c, relayAccountProvider, (s) => s.value?.loginUrl != null, what: '第一轮授权页打开');
    sheet.closeCurrent();
    await w.until(c, relayAccountProvider, (s) => s.value!.loggingIn == false, what: '第一轮取消');
    // 第二轮登录。
    unawaited(notifier.startDeviceLogin());
    await w.until(c, relayAccountProvider, (s) => s.value?.loginUrl != null, what: '第二轮授权页打开');
    // 模拟第一轮的迟到 close（旧呈现 id，与第二轮不同）。
    sheet.closeStale('sheet-1');
    // 第二轮登录未被误取消：仍 loggingIn 且 loginUrl 存在。
    await Future<void>.delayed(Duration.zero);
    final state = c.read(relayAccountProvider).value!;
    expect(state.loggingIn, isTrue, reason: '迟到的旧 close 不取消新一轮');
    expect(state.loginUrl, isNotNull);
    // 让第二轮正常完成。
    relay.pendingDeviceLogin!.complete(_user);
    await w.until(c, relayAccountProvider, (s) => s.value?.user != null, what: '第二轮登录成功');
  });
}
