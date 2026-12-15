import 'package:flutter/services.dart';

const _channel = MethodChannel('dsh/watch/pair');
final _device = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
final _proof = RegExp(r'^[A-Za-z0-9_-]{43}$');
Object? _owner;

/// Bind to one relay backend. Disposing a retired backend must never disconnect its successor.
void Function() bindWatchPairChannel(Future<bool> Function(Map<String, String>) authorize) {
  final owner = Object();
  _owner = owner;
  var busy = false;
  _channel.setMethodCallHandler((call) async {
    if (_owner != owner || busy || call.method != 'authorize') return null;
    final args = call.arguments;
    if (args is! Map || args.length != 4) return null;
    final fields = <String, String>{};
    for (final key in const ['deviceId', 'requestId', 'identityKey', 'codeChallenge']) {
      final value = args[key];
      if (value is! String || !(key == 'deviceId' ? _device : _proof).hasMatch(value)) return null;
      fields[key] = value;
    }
    busy = true;
    try {
      final approved = await authorize(Map.unmodifiable(fields)).timeout(const Duration(seconds: 5));
      return approved && _owner == owner ? 'approved' : null;
    } on Object {
      return null;
    } finally {
      busy = false;
    }
  });
  return () {
    if (_owner != owner) return;
    _owner = null;
    _channel.setMethodCallHandler(null);
  };
}
