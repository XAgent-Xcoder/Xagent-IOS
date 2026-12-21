/// App-owned local SQLite persistence of a session's authoritative events and
/// metadata.
///
/// The cold-start window (T0→T4) has no `DshClient` yet — `chat_state.dart`
/// returns `_retained(loading: false)` while `client == null`. This store fills
/// that first screen with the previous run's persisted history: `write` merges
/// an authoritative snapshot into SQLite without discarding older persisted
/// turns; `appendEvents` incrementally upserts live events and paged older
/// history (`loadOlder`) by `seq`; `read` reconstructs a `SessionSnapshotEvent`
/// ready for `ChatTranscript.apply`.
///
/// Live parts (running, pendingApprovals, pendingQuestions, activeAttempt) are
/// deliberately absent from the stored frame — `_retained` does not read them,
/// so a cold start shows history with no spinner and no stale approval cards.
///
/// Isolation is by per-account database file: `root/<account>.db`. Switching
/// accounts opens a different database; `clearAccount` closes and deletes it
/// (plus WAL/SHM sidecars and any legacy JSON directory) on logout.
library;

import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'local_session_store.dart';

/// The local session persistence store behind cold-start and incremental
/// history storage. Rooted in the App's private support directory; tests
/// override it with a temp directory.
final sessionSnapshotCacheProvider = FutureProvider<SessionSnapshotCache>((ref) async {
  final base = await getApplicationSupportDirectory();
  final cache = SessionSnapshotCache(Directory('${base.path}/snapshot-cache'));
  ref.onDispose(cache.close);
  return cache;
});

/// A read returns the snapshot already parsed and validated, or null on a
/// miss, a read that decodes to nothing, or a corrupt database.
typedef CachedSnapshot = SessionSnapshotEvent?;

class SessionSnapshotCache {
  SessionSnapshotCache(this.root, {this.maxSessions = 64, this.maxBytes = 16 * 1024 * 1024})
    : _store = LocalSessionStore(root);

  final Directory root;

  /// LRU cap on how many sessions one (account, host) keeps cached.
  final int maxSessions;

  /// Per-session byte cap for persisted events; oldest events are trimmed when
  /// exceeded, and a single snapshot larger than this cap is skipped.
  final int maxBytes;

  final LocalSessionStore _store;

  Future<CachedSnapshot> read(String account, String host, String session) async {
    return _store.readSnapshot(account, host, session, maxBytes: maxBytes);
  }

  Future<void> write(String account, String host, String session, SessionSnapshotEvent snapshot) async {
    _store.writeSnapshot(
      account,
      host,
      session,
      snapshot,
      maxSessions: maxSessions,
      maxBytes: maxBytes,
    );
  }

  /// Incrementally persists newly arrived live events or older history pages
  /// keyed by `seq`, without rewriting the entire session.
  Future<void> appendEvents(
    String account,
    String host,
    String session,
    List<SessionLogEvent> events, {
    int? cursor,
    bool? hasMore,
    SessionProjections? projections,
  }) async {
    _store.appendEvents(
      account,
      host,
      session,
      events,
      cursor: cursor,
      hasMore: hasMore,
      projections: projections,
      maxBytes: maxBytes,
    );
  }

  /// Removes one deleted session from local persistence.
  Future<void> deleteSession(String account, String host, String session) async {
    _store.deleteSession(account, host, session);
  }

  /// Removes every persisted session for [account] (the logout cleanup).
  Future<void> clearAccount(String account) => _store.clearAccount(account);

  /// Closes any open SQLite handles.
  void close() => _store.close();
}
