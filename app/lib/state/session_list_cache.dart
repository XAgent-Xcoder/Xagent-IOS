/// App-owned local cache of the drawer's session list, per (account, host).
///
/// The relay's `session/list` is only reachable while connected: when the mux
/// reconnects, [sessionsProvider] collapses to an empty list and the drawer
/// shows "正在连接". This store persists the last-known list so the drawer can
/// show the cached conversations during a disconnect or cold start, replacing
/// them with the authoritative list once the connection lands.
///
/// The wire format is the host's `session/list` shape (a list of summary raw
/// maps), so [SessionSummary.fromJson] — the same tolerant parser the live
/// feed uses — recovers every row without a bespoke DTO. A per-file size guard
/// skips an oversized list (it reads null, degrading to the no-cache state),
/// and a corrupt or truncated file reads null, never throwing into the cold
/// path. Isolation is by path: `root/<account>/<host>.json`; `clearAccount`
/// removes the directory on logout.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'hosts_state.dart';

class SessionListCache {
  SessionListCache(this.root, {this.maxBytes = 256 * 1024});

  final Directory root;

  /// Hard cap on one host's stored bytes; larger lists are not written.
  final int maxBytes;

  /// The host's last session list, or null on a miss, a read that decodes to
  /// nothing, or a file truncated mid-write.
  Future<List<SessionSummary>?> read(String account, String host) async {
    if (!_safeSegment(account) || !_safeSegment(host)) return null;
    final file = _file(account, host);
    try {
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      if (utf8.encode(text).length > maxBytes) return null;
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, Object?>) return null;
      final sessions = decoded['sessions'];
      if (sessions is! List) return null;
      return sessions.map((raw) => SessionSummary.fromJson(raw)).toList(growable: false);
    } on FormatException {
      return null;
    }
  }

  Future<void> write(String account, String host, List<SessionSummary> sessions) async {
    if (!_safeSegment(account) || !_safeSegment(host)) return;
    final frame = {'sessions': [for (final s in sessions) _wire(s)]};
    final bytes = utf8.encode(jsonEncode(frame));
    if (bytes.length > maxBytes) return;
    final file = _file(account, host);
    try {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } on FileSystemException {
      return;
    }
  }

  /// One row's wire shape, round-trip-safe through [SessionSummary.fromJson].
  /// Unlike [SessionSummary.raw] (which `copyWith` leaves stale), this carries
  /// the current fields so in-place updates survive a read.
  static Map<String, Object?> _wire(SessionSummary s) => {
    'sessionId': s.sessionId,
    'updatedAt': s.updatedAt.millisecondsSinceEpoch,
    'running': s.running,
    'blank': s.blank,
    'agentAvailable': s.agentAvailable,
    if (s.cwd != null) 'cwd': s.cwd,
    if (s.parentSessionId != null) 'parentSessionId': s.parentSessionId,
    if (s.origin != null) 'origin': s.origin,
    'projections': {'asOfSeq': s.projections.asOfSeq, 'values': s.projections.values},
  };

  /// Removes every cached list for [account] (the logout cleanup).
  Future<void> clearAccount(String account) async {
    if (!_safeSegment(account)) return;
    final directory = Directory('${root.path}/$account');
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  File _file(String account, String host) => File('${root.path}/$account/$host.json');

  static bool _safeSegment(String value) =>
      value.isNotEmpty && value.length <= 128 && !value.contains('/') && !value.contains('\\') && value != '.' && value != '..';
}

/// The live session-list cache: null when not signed in.
///
/// 不依赖活连接：缓存的读/写调用方（`_cachedSessionList` / `_persistSessionList`）
/// 自己拿 host 参数判断 relay 与否。若这里再 watch activeConnection，离线时
/// （进程活着但连接已死、冷启动还没连上）provider 返回 null，磁盘里明明有的
/// 持久化列表就读不出来——侧边栏空白。账号在离线时仍存于内存（冷启动时由
/// _warmSessionList 监听账号落地补数），所以只需账号这道门槛。
final sessionListCacheProvider = FutureProvider<SessionListCache?>((ref) async {
  final accountId = ref.watch(relayAccountProvider.select((a) => a.value?.user?.id));
  if (accountId == null || accountId.isEmpty) return null;
  final base = await getApplicationSupportDirectory();
  return SessionListCache(Directory('${base.path}/session-list-cache'));
});
