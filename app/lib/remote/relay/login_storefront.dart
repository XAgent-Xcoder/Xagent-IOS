import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart' show RemoteConnectException, RemoteFailure, StorefrontGroup;
import 'package:flutter/services.dart';

const _channel = MethodChannel('dsh/login/storefront');

typedef _Snapshot = ({StorefrontGroup group, String? marker});

/// Keep the opaque marker local to one attempt. Only the group reaches the API.
Future<StorefrontGroup> Function() createLoginStorefrontReader() {
  _Snapshot? initial;
  return () async {
    final current = await _readSnapshot();
    initial ??= current;
    if (current != initial) {
      throw const RemoteConnectException(
        RemoteFailure('STOREFRONT_CHANGED', 'The storefront changed. Please sign in again.', retryable: true),
      );
    }
    return current.group;
  };
}

Future<StorefrontGroup> readLoginStorefront() async => (await _readSnapshot()).group;

Future<_Snapshot> _readSnapshot() async {
  const unavailable = (group: StorefrontGroup.unknown, marker: null);
  try {
    final value = await _channel.invokeMethod<Object>('current').timeout(const Duration(seconds: 3));
    if (value case {'group': final String name, 'marker': final String marker} when marker.isNotEmpty) {
      final group = switch (name) {
        'mainland' => StorefrontGroup.mainland,
        'international' => StorefrontGroup.international,
        'unknown' => StorefrontGroup.unknown,
        _ => null,
      };
      if (group != null) return (group: group, marker: marker);
    }
    return unavailable;
  } on MissingPluginException {
    return unavailable;
  } on PlatformException {
    return unavailable;
  } on TimeoutException {
    return unavailable;
  }
}
