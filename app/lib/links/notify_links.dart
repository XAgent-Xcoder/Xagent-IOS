// xagent://notify/open 链接处理器：点灵动岛 / 锁屏活动卡片后打开对应会话。
// host / sessionId 从 URL query 解出。open 回调由注册方（LinkHost）注入，
// 缺省时不打开——纯函数本身不依赖任何 Provider，便于测试。

import 'app_links.dart';
import 'dart:convert';

import 'package:flutter/material.dart' show VoidCallback;
import '../state/hosts_state.dart' show HostRef;

/// 注册 `notify/open` 处理器。
///
/// - host 形如 "notify/open"（LinkRouter 的 host + path 前缀匹配）。
/// - URL query：`host=<HostRef.encode()>`、`sessionId=<id>`，缺一即返回 false。
/// - [open] 缺省时返回 false（不打开）；注入时由调用方负责打开会话。
/// - 返回注销函数。
VoidCallback registerNotifyLinks(
  LinkRouter router, {
  Future<void> Function(HostRef host, String sessionId)? open,
}) {
  final handler = open;
  if (handler == null) return () {}; // 纯函数无 open 回调：不注册，避免误吞
  return router.registerLinkHandler('notify/open', (uri) async {
    final hostParam = uri.queryParameters['host'];
    final sessionId = uri.queryParameters['sessionId'];
    if (hostParam == null || hostParam.isEmpty || sessionId == null || sessionId.isEmpty) {
      return false;
    }
    final host = _notificationHost(hostParam);
    if (host == null) return false;
    await handler(host, sessionId);
    return true;
  });
}

// HostRef.decode defaults to local for malformed preferences. A notification
// must not open a different machine when its target is missing or corrupted.
HostRef? _notificationHost(String raw) {
  final host = HostRef.decode(raw);
  if (!host.isLocal) return host;
  if (raw == 'local' || raw == 'local:local') return HostRef.local;
  if (raw.trimLeft().startsWith('{')) {
    try {
      final obj = jsonDecode(raw);
      if (obj is Map && obj['kind'] == 'local' && obj['id'] == 'local') return HostRef.local;
    } on FormatException {
      return null;
    }
    return null;
  }
  final separator = raw.indexOf(':');
  if (separator < 1) return null;
  final id = raw.substring(separator + 1);
  if (id.trim().isEmpty) return null;
  return switch (raw.substring(0, separator)) {
    'ssh' => HostRef.ssh(id),
    'relay' => HostRef.relay(id),
    'orca' => HostRef.orca(id),
    _ => null,
  };
}
