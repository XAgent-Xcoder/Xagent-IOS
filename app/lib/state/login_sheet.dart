// App 内登录页（iOS: ASWebAuthenticationSession）。
//
// 设备流登录的完成由手机侧轮询 `RelayLoginSession.completed` 判定，不依赖登录网页
// 重定向回来。因此 [show] 只负责"把网页呈现给用户并报告是否呈现成功"，[closed] 只在
// **用户主动关掉某一次呈现**（下滑系统授权页，或网页重定向回 callback scheme）时触发。
//
// [show] 返回一个不重复的呈现 id（[closed] 用它配对），[closed] 携带被关掉的那次 id。
// 控制器只响应与当前呈现匹配的 id——登录 1 的 sheet 在登录 2 开始后才被滑掉，这个迟到的
// closed 不匹配当前 id，不会误取消登录 2（评审点 4）。
//
// 平台事实（决定 [closed] 的语义，不假装能做到平台做不到的事）：
// ASWebAuthenticationSession 没有程序化 dismiss API——sheet 只能被用户关掉。所以
// "登录成功"（轮询到）时，Dart 侧的状态会立即切到已登录、等待页消失，但系统 sheet
// 仍挂着，要用户下滑才关。用户下滑触发 [closed]（携带当时的呈现 id），控制器若此刻
// 没有在登录（id 不匹配或已登出）就忽略，不把它当成取消。
//
// 桌面 / 无原生侧（widget 测试）走 [LoginSheet.unsupported]，show 返回 null，
// 控制器据此回落到旧的浏览器 opener 或给出"无法打开登录页"错误。

import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

abstract interface class LoginSheet {
  /// Presents [url] in the system auth sheet. Returns the presentation id
  /// (non-null only if the sheet actually appeared). The device-login page never
  /// redirects back to our scheme, so a successful login is detected by polling,
  /// not by this returning.
  Future<String?> show(Uri url);

  /// The user dismissed the sheet with id [show] returned (swipe-down, or the
  /// page redirected to the callback scheme). One event per presentation.
  Stream<String> get closed;

  /// No native auth sheet (desktop, or the platform channel is absent). [show]
  /// reports failure so the controller can fall back.
  static const unsupported = _UnsupportedLoginSheet();
}

class _UnsupportedLoginSheet implements LoginSheet {
  const _UnsupportedLoginSheet();

  @override
  Future<String?> show(Uri url) async => null;

  @override
  Stream<String> get closed => const Stream<String>.empty();
}

/// The real bridge: a `dsh/auth` MethodChannel (ios/Runner/DshGoChannels.swift
/// presents the ASWebAuthenticationSession).
class PlatformLoginSheet implements LoginSheet {
  PlatformLoginSheet([MethodChannel? channel]) : _channel = channel ?? const MethodChannel('dsh/auth') {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final _closed = StreamController<String>.broadcast();
  final _ids = Random();
  String? _pendingId;

  Future<void> _onCall(MethodCall call) async {
    if (call.method == 'closed') {
      // Native echoes back the id it presented (it generated it too), so a
      // stale dismissal from a superseded login never matches the current one.
      final id = call.arguments is String ? call.arguments as String : null;
      if (id != null && !_closed.isClosed) _closed.add(id);
    }
  }

  @override
  Future<String?> show(Uri url) async {
    try {
      _pendingId = 'sheet-${_ids.nextInt(1 << 32)}';
      final ok = await _channel.invokeMethod<bool>('show', <String, String>{'url': url.toString(), 'id': _pendingId!});
      return ok == true ? _pendingId : null;
    } on MissingPluginException {
      return null; // no native side (widget tests, desktop)
    } on PlatformException {
      return null; // presentation failed (no window scene yet, bad URL, …)
    } finally {
      _pendingId = null;
    }
  }

  @override
  Stream<String> get closed => _closed.stream;

  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _closed.close();
  }
}
