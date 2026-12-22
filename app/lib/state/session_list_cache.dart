/// App-owned local SQLite persistence of the drawer's session list, per
/// (account, host).
///
/// The relay's `session/list` is only reachable while connected: when the mux
/// reconnects, [sessionsProvider] collapses to an empty list and the drawer
/// shows "正在连接". This store persists the last-known list so the drawer can
/// show the cached conversations during a disconnect or cold start, replacing
/// them with the authoritative list once the connection lands, and supports
/// incremental single-row `upsert` / `remove` for in-place `$events` edges.
///
/// Isolation is by per-account database file: `root/<account>.db`;
/// `clearAccount` closes and deletes it (plus WAL/SHM sidecars and any legacy
/// JSON directory) on logout.
library;

import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'local_session_store.dart';

class SessionListCache {
  SessionListCache(this.root, {this.maxBytes = 4 * 1024 * 1024}) : _store = LocalSessionStore(root);

  final Directory root;

  /// Hard cap on one host's stored summary payload; larger lists are skipped.
  final int maxBytes;

  final LocalSessionStore _store;

  /// The host's last session list, or null on a miss or corrupt database.
  Future<List<SessionSummary>?> read(String account, String host) async {
    return _store.readSummaries(account, host);
  }

  Future<void> write(String account, String host, List<SessionSummary> sessions) async {
    _store.writeSummaries(account, host, sessions, maxBytes: maxBytes);
  }

  /// Incrementally inserts or updates a single session summary row without
  /// rewriting the whole list.
  Future<void> upsert(String account, String host, SessionSummary summary) async {
    _store.upsertSummary(account, host, summary);
  }

  /// Incrementally removes a single session summary row.
  Future<void> remove(String account, String host, String sessionId) async {
    _store.removeSummary(account, host, sessionId);
  }

  /// Removes all persisted summaries for a deleted host (e.g. removed SSH host).
  Future<void> deleteHost(String account, String host) async {
    _store.deleteHostSummaries(account, host);
  }

  /// Removes every persisted list for [account] (the logout cleanup).
  Future<void> clearAccount(String account) => _store.clearAccount(account);

  /// Closes any open SQLite handles.
  void close() => _store.close();
}

/// The live session-list cache.
///
/// 不依赖活连接也不 watch `relayAccountProvider`（避免登出清理缓存时与
/// `RelayAccountController` 形成循环依赖）：所有读/写调用方均自行校验
/// `accountId` 与 relay host，离线与冷启动均可安全读取磁盘中的持久化列表。
final sessionListCacheProvider = FutureProvider<SessionListCache?>((ref) async {
  final base = await getApplicationSupportDirectory();
  final cache = SessionListCache(Directory('${base.path}/session-list-cache'));
  ref.onDispose(cache.close);
  return cache;
});
