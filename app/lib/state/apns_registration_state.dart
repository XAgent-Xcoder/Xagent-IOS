// 把本机的 APNs 推送地址登记到 Server。App 被挂起或划掉后本地通知发不出来，
// Server 用这个地址向 Host 所属账号的每台 iPhone 发横幅通知。它和 Host Live
// Activity 的订阅是两条独立通道：那边每个活动一个 ActivityKit 令牌，用来更新
// 灵动岛；这边每台设备一个系统推送地址，只管横幅。

import 'dart:async';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../remote/relay/dsh_remote_backend.dart';
import 'notify_state.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'platform_state.dart';

/// iOS 上把推送地址登记到 Server；其他平台不做任何事。
///
/// 三个入口各登记一次：启动时读原生层缓存的地址、系统交付或轮换新地址、连接
/// 建立或变化（地址可能先于登录就绪）。Server 端按设备幂等，重复登记无副作用。
/// 登记失败（未登录、网络未通）不重试，等下一个入口触发。
final iosApnsRegistrationProvider = Provider<void>((ref) {
  if (!ref.watch(isIosProvider)) return;
  final channel = ref.read(notifyChannelProvider);
  ref.listen(activeConnectionProvider, (previous, next) {
    if (next.value == null) return;
    unawaited(_register(ref));
  });
  unawaited(_listenForTokens(ref, channel));
});

Future<void> _listenForTokens(Ref ref, NotifyChannel channel) async {
  // 规则同 taps：原生侧确认存在后才激活事件流。
  if (!(await channel.status()).native) return;
  await _register(ref);
  final subscription = channel.apnsTokens.listen((_) => unawaited(_register(ref)));
  ref.onDispose(subscription.cancel);
}

Future<void> _register(Ref ref) async {
  final token = await ref.read(notifyChannelProvider).apnsToken();
  if (token == null || token.isEmpty) return;
  final backend = ref.read(relayBackendProvider);
  final account = backend is DshRemoteRelayBackend ? backend.account : null;
  if (account == null) return;
  try {
    final bearer = await account.accessToken();
    await account.api.iosApnsRegister(
      bearer,
      apnsToken: token,
      environment: kReleaseMode ? 'production' : 'development',
    );
  } catch (_) {
    // 未登录或请求失败：下一个入口（令牌轮换、连接重建）会再试。
  }
}
