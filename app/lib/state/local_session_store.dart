/// SQLite-backed per-account local persistence for remote sessions and lists.
///
/// Isolation is enforced at the database-file boundary: `<root>/<account>.db`.
/// Switching accounts opens a different SQLite file; `clearAccount` closes the
/// handle and deletes `<account>.db` (plus WAL/SHM sidecars and any legacy JSON
/// directory).
///
/// Events are stored keyed by `(host_id, session_id, seq)` so live messages and
/// paged older history (`loadOlder`) are upserted incrementally without
/// rewriting the entire session. A fresh Host snapshot merges into the stored
/// event log instead of discarding previously persisted older turns.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';

import 'local_sqlite.dart';

const int _schemaVersion = 1;

class LocalSessionStore {
  LocalSessionStore(this.root);

  final Directory root;
  final Map<String, LocalSqlite> _dbs = {};
  int _clockTick = 0;

  int _nextStamp() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _clockTick = now > _clockTick ? now : _clockTick + 1;
    return _clockTick;
  }

  File dbFile(String account) => File('${root.path}/$account.db');

  /// Opens (or returns cached) SQLite handle for [account]. If the file is
  /// corrupt, drops it and returns null when [recreate] is false or recreates a
  /// clean database when [recreate] is true.
  LocalSqlite? _open(String account, {required bool recreate}) {
    if (!isSafeSegment(account)) return null;
    final existing = _dbs[account];
    if (existing != null && !existing.isClosed) return existing;

    final file = dbFile(account);
    if (!recreate && !file.existsSync()) return null;

    try {
      file.parent.createSync(recursive: true);
      final db = LocalSqlite.open(file.path);
      _ensureSchema(db);
      _dbs[account] = db;
      return db;
    } on Object {
      _closeAndDelete(account);
      if (!recreate) return null;
      try {
        file.parent.createSync(recursive: true);
        final db = LocalSqlite.open(file.path);
        _ensureSchema(db);
        _dbs[account] = db;
        return db;
      } on Object {
        return null;
      }
    }
  }

  void _ensureSchema(LocalSqlite db) {
    final versionRows = db.query('PRAGMA user_version');
    final version = (versionRows.firstOrNull?['user_version'] as int?) ?? 0;
    if (version == _schemaVersion) return;

    db.transaction(() {
      if (version != 0 && version != _schemaVersion) {
        db.execute('DROP TABLE IF EXISTS session_events');
        db.execute('DROP TABLE IF EXISTS session_meta');
        db.execute('DROP TABLE IF EXISTS session_summaries');
      }
      db.execute('''
        CREATE TABLE IF NOT EXISTS session_meta (
          host_id TEXT NOT NULL,
          session_id TEXT NOT NULL,
          header_json TEXT NOT NULL,
          cursor INTEGER NOT NULL,
          has_more INTEGER NOT NULL,
          projections_json TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          last_accessed_at INTEGER NOT NULL,
          PRIMARY KEY (host_id, session_id)
        )
      ''');
      db.execute('''
        CREATE TABLE IF NOT EXISTS session_events (
          host_id TEXT NOT NULL,
          session_id TEXT NOT NULL,
          seq INTEGER NOT NULL,
          time_ms INTEGER NOT NULL,
          type TEXT NOT NULL,
          event_json TEXT NOT NULL,
          byte_size INTEGER NOT NULL,
          PRIMARY KEY (host_id, session_id, seq)
        )
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS idx_session_events_lookup
        ON session_events (host_id, session_id, seq)
      ''');
      db.execute('''
        CREATE TABLE IF NOT EXISTS session_summaries (
          host_id TEXT NOT NULL,
          session_id TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          sort_order INTEGER NOT NULL,
          summary_json TEXT NOT NULL,
          PRIMARY KEY (host_id, session_id)
        )
      ''');
      db.execute('PRAGMA user_version = $_schemaVersion');
    });
  }

  /// Reads the stored session snapshot (meta + all persisted events ordered by
  /// `seq`), or null on a miss or corrupt file.
  SessionSnapshotEvent? readSnapshot(String account, String host, String session, {int? maxBytes}) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return null;
    final db = _open(account, recreate: false);
    if (db == null) return null;
    try {
      final metaRows = db.query(
        'SELECT header_json, cursor, has_more, projections_json FROM session_meta WHERE host_id = ? AND session_id = ?',
        [host, session],
      );
      if (metaRows.isEmpty) return null;
      final meta = metaRows.first;

      final eventRows = db.query(
        'SELECT event_json, byte_size FROM session_events WHERE host_id = ? AND session_id = ? ORDER BY seq ASC',
        [host, session],
      );

      if (maxBytes != null) {
        var total = (meta['header_json'] as String).length + (meta['projections_json'] as String).length;
        for (final row in eventRows) {
          total += (row['byte_size'] as int?) ?? 0;
          if (total > maxBytes) return null;
        }
      }

      final headerMap = jsonDecode(meta['header_json'] as String);
      final projMap = jsonDecode(meta['projections_json'] as String);
      if (headerMap is! Map<String, Object?> || projMap is! Map<String, Object?>) return null;

      final records = <Map<String, Object?>>[];
      for (final row in eventRows) {
        final decoded = jsonDecode(row['event_json'] as String);
        if (decoded is Map<String, Object?>) {
          records.add({'event': decoded});
        }
      }

      final frame = <String, Object?>{
        'type': 'snapshot',
        'header': headerMap,
        'cursor': meta['cursor'] as int,
        'records': records,
        'hasMore': (meta['has_more'] as int) != 0,
        'projections': projMap,
      };
      final event = parseFollowFrame(session, frame);
      if (event is! SessionSnapshotEvent || event.header.id.isEmpty) return null;

      db.execute(
        'UPDATE session_meta SET last_accessed_at = ? WHERE host_id = ? AND session_id = ?',
        [_nextStamp(), host, session],
      );
      return event;
    } on Object {
      _closeAndDelete(account);
      return null;
    }
  }

  /// Merges an authoritative snapshot into SQLite: upserts metadata and each
  /// event by `seq`, preserving any older events already persisted locally.
  void writeSnapshot(
    String account,
    String host,
    String session,
    SessionSnapshotEvent snapshot, {
    required int maxSessions,
    required int maxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;

    final headerJson = jsonEncode(snapshot.header.toJson());
    final projJson = jsonEncode({
      'asOfSeq': snapshot.projections.asOfSeq,
      'values': snapshot.projections.values,
    });
    final encodedEvents = <(SessionLogEvent, String, int)>[];
    var incomingBytes = utf8.encode(headerJson).length + utf8.encode(projJson).length;
    for (final e in snapshot.events) {
      final json = jsonEncode(e.toJson());
      final len = utf8.encode(json).length;
      incomingBytes += len;
      if (incomingBytes > maxBytes) return; // oversized snapshot: skip write
      encodedEvents.add((e, json, len));
    }

    final db = _open(account, recreate: true);
    if (db == null) return;
    final stamp = _nextStamp();
    try {
      db.transaction(() {
        final existing = db.query(
          'SELECT cursor, has_more FROM session_meta WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        final minExistingRow = db.query(
          'SELECT MIN(seq) AS min_seq FROM session_events WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        final minExistingSeq = minExistingRow.firstOrNull?['min_seq'] as int?;
        final minIncomingSeq = snapshot.events.isEmpty ? null : snapshot.events.first.seq;

        // If we already hold older events before the incoming snapshot window,
        // keep our existing `has_more` flag because the incoming snapshot only
        // knows whether there are events before its own window.
        final bool hasMore;
        if (existing.isNotEmpty &&
            minExistingSeq != null &&
            minIncomingSeq != null &&
            minExistingSeq < minIncomingSeq) {
          hasMore = (existing.first['has_more'] as int) != 0;
        } else {
          hasMore = snapshot.hasMore;
        }
        final int mergedCursor = existing.isEmpty
            ? snapshot.cursor
            : (snapshot.cursor >= (existing.first['cursor'] as int)
                  ? snapshot.cursor
                  : (existing.first['cursor'] as int));

        db.execute(
          '''
          INSERT OR REPLACE INTO session_meta
            (host_id, session_id, header_json, cursor, has_more, projections_json, updated_at, last_accessed_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          [host, session, headerJson, mergedCursor, hasMore ? 1 : 0, projJson, stamp, stamp],
        );

        for (final (e, json, len) in encodedEvents) {
          db.execute(
            '''
            INSERT OR REPLACE INTO session_events
              (host_id, session_id, seq, time_ms, type, event_json, byte_size)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ''',
            [host, session, e.seq, e.time.millisecondsSinceEpoch, e.type, json, len],
          );
        }

        _trimSessionBytes(db, host, session, maxBytes);
        _pruneSessionsLru(db, host, maxSessions);
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Incrementally appends live events or paged older history into SQLite
  /// without rewriting existing rows. No-op if the session has no metadata yet.
  void appendEvents(
    String account,
    String host,
    String session,
    List<SessionLogEvent> events, {
    int? cursor,
    bool? hasMore,
    SessionProjections? projections,
    required int maxBytes,
  }) {
    if (events.isEmpty && cursor == null && hasMore == null && projections == null) return;
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;
    final db = _open(account, recreate: false);
    if (db == null) return;

    final encoded = <(SessionLogEvent, String, int)>[];
    for (final e in events) {
      final json = jsonEncode(e.toJson());
      final len = utf8.encode(json).length;
      if (len > maxBytes) continue;
      encoded.add((e, json, len));
    }

    final stamp = _nextStamp();
    try {
      db.transaction(() {
        final existing = db.query(
          'SELECT cursor, has_more, projections_json FROM session_meta WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        if (existing.isEmpty) return;
        final row = existing.first;
        var nextCursor = row['cursor'] as int;
        if (cursor != null && cursor > nextCursor) nextCursor = cursor;
        for (final (e, json, len) in encoded) {
          if (e.seq > nextCursor) nextCursor = e.seq;
          db.execute(
            '''
            INSERT OR REPLACE INTO session_events
              (host_id, session_id, seq, time_ms, type, event_json, byte_size)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ''',
            [host, session, e.seq, e.time.millisecondsSinceEpoch, e.type, json, len],
          );
        }

        final nextHasMore = hasMore != null ? (hasMore ? 1 : 0) : (row['has_more'] as int);
        final nextProj = projections != null
            ? jsonEncode({'asOfSeq': projections.asOfSeq, 'values': projections.values})
            : (row['projections_json'] as String);

        db.execute(
          '''
          UPDATE session_meta
          SET cursor = ?, has_more = ?, projections_json = ?, updated_at = ?, last_accessed_at = ?
          WHERE host_id = ? AND session_id = ?
          ''',
          [nextCursor, nextHasMore, nextProj, stamp, stamp, host, session],
        );

        _trimSessionBytes(db, host, session, maxBytes);
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Removes a single session's persisted metadata and events.
  void deleteSession(String account, String host, String session) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;
    final db = _open(account, recreate: false);
    if (db == null) return;
    try {
      db.transaction(() {
        db.execute('DELETE FROM session_events WHERE host_id = ? AND session_id = ?', [host, session]);
        db.execute('DELETE FROM session_meta WHERE host_id = ? AND session_id = ?', [host, session]);
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Reads all persisted session summaries for `(account, host)`.
  List<SessionSummary>? readSummaries(String account, String host) {
    if (!isSafeSegment(account) || !isSafeSegment(host)) return null;
    final db = _open(account, recreate: false);
    if (db == null) return null;
    try {
      final rows = db.query(
        'SELECT summary_json FROM session_summaries WHERE host_id = ? ORDER BY sort_order ASC',
        [host],
      );
      if (rows.isEmpty) return null;
      final out = <SessionSummary>[];
      for (final row in rows) {
        final decoded = jsonDecode(row['summary_json'] as String);
        if (decoded is Map<String, Object?>) {
          out.add(SessionSummary.fromJson(decoded));
        }
      }
      return out.isEmpty ? null : List.unmodifiable(out);
    } on Object {
      _closeAndDelete(account);
      return null;
    }
  }

  /// Incrementally reconciles the persisted session list for `(account, host)`
  /// inside a single transaction: only changed/added rows are written and only
  /// removed rows are deleted, avoiding full-table churn on unchanged refreshes.
  void writeSummaries(
    String account,
    String host,
    List<SessionSummary> sessions, {
    required int maxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host)) return;
    final encoded = <(SessionSummary, String)>[];
    var totalBytes = 0;
    for (final s in sessions) {
      final json = jsonEncode(_wireSummary(s));
      totalBytes += utf8.encode(json).length;
      if (totalBytes > maxBytes) return;
      encoded.add((s, json));
    }

    final db = _open(account, recreate: true);
    if (db == null) return;
    try {
      db.transaction(() {
        final existingRows = db.query(
          'SELECT session_id, sort_order, summary_json FROM session_summaries WHERE host_id = ?',
          [host],
        );
        final existing = <String, (int, String)>{
          for (final row in existingRows)
            row['session_id'] as String: (row['sort_order'] as int, row['summary_json'] as String),
        };
        final incomingIds = <String>{};
        for (var i = 0; i < encoded.length; i++) {
          final (s, json) = encoded[i];
          incomingIds.add(s.sessionId);
          final prev = existing[s.sessionId];
          if (prev != null && prev.$1 == i && prev.$2 == json) continue;
          db.execute(
            '''
            INSERT OR REPLACE INTO session_summaries
              (host_id, session_id, updated_at, sort_order, summary_json)
            VALUES (?, ?, ?, ?, ?)
            ''',
            [host, s.sessionId, s.updatedAt.millisecondsSinceEpoch, i, json],
          );
        }
        for (final staleId in existing.keys) {
          if (!incomingIds.contains(staleId)) {
            db.execute(
              'DELETE FROM session_summaries WHERE host_id = ? AND session_id = ?',
              [host, staleId],
            );
          }
        }
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Incrementally inserts or updates a single session summary row.
  void upsertSummary(String account, String host, SessionSummary summary) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(summary.sessionId)) return;
    final db = _open(account, recreate: true);
    if (db == null) return;
    final json = jsonEncode(_wireSummary(summary));
    try {
      db.transaction(() {
        final existing = db.query(
          'SELECT sort_order FROM session_summaries WHERE host_id = ? AND session_id = ?',
          [host, summary.sessionId],
        );
        final int order;
        if (existing.isNotEmpty) {
          order = existing.first['sort_order'] as int;
        } else {
          final maxRow = db.query(
            'SELECT COALESCE(MAX(sort_order), -1) AS max_order FROM session_summaries WHERE host_id = ?',
            [host],
          );
          order = ((maxRow.firstOrNull?['max_order'] as int?) ?? -1) + 1;
        }
        db.execute(
          '''
          INSERT OR REPLACE INTO session_summaries
            (host_id, session_id, updated_at, sort_order, summary_json)
          VALUES (?, ?, ?, ?, ?)
          ''',
          [host, summary.sessionId, summary.updatedAt.millisecondsSinceEpoch, order, json],
        );
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Incrementally removes a single session summary row.
  void removeSummary(String account, String host, String sessionId) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(sessionId)) return;
    final db = _open(account, recreate: false);
    if (db == null) return;
    try {
      db.execute(
        'DELETE FROM session_summaries WHERE host_id = ? AND session_id = ?',
        [host, sessionId],
      );
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Removes all persisted data for [account] (SQLite DB + WAL/SHM + any legacy
  /// JSON cache directory under `<root>/<account>`).
  Future<void> clearAccount(String account) async {
    if (!isSafeSegment(account)) return;
    _closeAndDelete(account);
    final legacyDir = Directory('${root.path}/$account');
    try {
      if (await legacyDir.exists()) await legacyDir.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  void close() {
    for (final db in _dbs.values) {
      db.close();
    }
    _dbs.clear();
  }

  void _closeAndDelete(String account) {
    _dbs.remove(account)?.close();
    for (final suffix in const ['', '-wal', '-shm']) {
      final f = File('${root.path}/$account.db$suffix');
      try {
        if (f.existsSync()) f.deleteSync();
      } on FileSystemException {
        // Best-effort cleanup.
      }
    }
  }

  void _trimSessionBytes(LocalSqlite db, String host, String session, int maxBytes) {
    final sumRow = db.query(
      'SELECT COALESCE(SUM(byte_size), 0) AS total FROM session_events WHERE host_id = ? AND session_id = ?',
      [host, session],
    );
    var total = (sumRow.firstOrNull?['total'] as int?) ?? 0;
    if (total <= maxBytes) return;

    final oldest = db.query(
      'SELECT seq, byte_size FROM session_events WHERE host_id = ? AND session_id = ? ORDER BY seq ASC',
      [host, session],
    );
    var trimmed = false;
    for (final row in oldest) {
      if (total <= maxBytes) break;
      final seq = row['seq'] as int;
      final size = (row['byte_size'] as int?) ?? 0;
      db.execute(
        'DELETE FROM session_events WHERE host_id = ? AND session_id = ? AND seq = ?',
        [host, session, seq],
      );
      total -= size;
      trimmed = true;
    }
    if (trimmed) {
      db.execute(
        'UPDATE session_meta SET has_more = 1 WHERE host_id = ? AND session_id = ?',
        [host, session],
      );
    }
  }

  void _pruneSessionsLru(LocalSqlite db, String host, int maxSessions) {
    final rows = db.query(
      'SELECT session_id FROM session_meta WHERE host_id = ? ORDER BY last_accessed_at ASC',
      [host],
    );
    final excess = rows.length - maxSessions;
    if (excess <= 0) return;
    for (var i = 0; i < excess; i++) {
      final victim = rows[i]['session_id'] as String;
      db.execute('DELETE FROM session_events WHERE host_id = ? AND session_id = ?', [host, victim]);
      db.execute('DELETE FROM session_meta WHERE host_id = ? AND session_id = ?', [host, victim]);
    }
  }

  static Map<String, Object?> _wireSummary(SessionSummary s) => {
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

  static bool isSafeSegment(String value) =>
      value.isNotEmpty &&
      value.length <= 128 &&
      !value.contains('/') &&
      !value.contains('\\') &&
      value != '.' &&
      value != '..';
}
