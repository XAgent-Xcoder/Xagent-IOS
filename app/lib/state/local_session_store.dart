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
///
/// Key guarantees:
/// - **Bounded tail-window reads**: cold start loads only the newest
///   `<= 1500` events / `<= 2 MiB`, leaving older turns in SQLite for zero-RPC
///   local `pageBefore` pagination.
/// - **Credential masking**: all persisted JSON payloads pass through
///   [maskCredentials] before hitting disk.
/// - **Contiguity guard**: disconnected high-seq events (e.g. a `snapshotFirst`
///   tail window arriving before its gap fill) are buffered in memory and never
///   advance the persisted `cursor` until the missing `seq` range lands.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';

import 'credential_mask.dart';
import 'local_sqlite.dart';

const int _schemaVersion = 1;
const int _maxPendingGapEvents = 1000;

/// Default tail-window limits when warming a session from SQLite.
const int defaultReadMaxEvents = 1500;
const int defaultReadMaxBytes = 2 * 1024 * 1024;

/// Default local pagination limits for `loadOlder` (`pageBefore`).
const int defaultPageMaxEvents = 500;
const int defaultPageMaxBytes = 2 * 1024 * 1024;

class _PendingGapBuffer {
  final Map<int, SessionLogEvent> events = {};
  int? cursor;
  SessionProjections? projections;
}

class LocalSessionStore {
  LocalSessionStore(this.root);

  final Directory root;
  final Map<String, LocalSqlite> _dbs = {};
  final Map<(String, String, String), _PendingGapBuffer> _pending = {};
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

  /// Reads the newest tail window of a session snapshot (at most
  /// [maxTailEvents] and [maxTailBytes], keeping at least the newest event),
  /// setting `hasMore = true` whenever older events remain in SQLite or on the
  /// Host.
  SessionSnapshotEvent? readSnapshot(
    String account,
    String host,
    String session, {
    int? maxBytes,
    int maxTailEvents = defaultReadMaxEvents,
    int maxTailBytes = defaultReadMaxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return null;
    final db = _open(account, recreate: false);
    if (db == null) return null;
    try {
      final snapshot = _readSnapshotFromDb(
        db,
        host,
        session,
        maxBytes: maxBytes,
        maxTailEvents: maxTailEvents,
        maxTailBytes: maxTailBytes,
      );
      if (snapshot == null) return null;
      db.execute(
        'UPDATE session_meta SET last_accessed_at = ? WHERE host_id = ? AND session_id = ?',
        [_nextStamp(), host, session],
      );
      return snapshot;
    } on Object {
      _closeAndDelete(account);
      return null;
    }
  }

  /// Read-only isolated entry point suitable for `Isolate.run`: opens a
  /// short-lived SQLite handle (WAL-safe concurrent reader), decodes the tail
  /// window off the UI thread, and closes the handle. Returns `(snapshot,
  /// corrupt)` so the main isolate can touch LRU or wipe a corrupt database.
  static (SessionSnapshotEvent?, bool) readSnapshotIsolated(
    String rootPath,
    String account,
    String host,
    String session, {
    int? maxBytes,
    int maxTailEvents = defaultReadMaxEvents,
    int maxTailBytes = defaultReadMaxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) {
      return (null, false);
    }
    final file = File('$rootPath/$account.db');
    if (!file.existsSync()) return (null, false);
    LocalSqlite? db;
    try {
      db = LocalSqlite.open(file.path);
      final versionRows = db.query('PRAGMA user_version');
      final version = (versionRows.firstOrNull?['user_version'] as int?) ?? 0;
      if (version != _schemaVersion) return (null, false);
      final snapshot = _readSnapshotFromDb(
        db,
        host,
        session,
        maxBytes: maxBytes,
        maxTailEvents: maxTailEvents,
        maxTailBytes: maxTailBytes,
      );
      return (snapshot, false);
    } on Object {
      return (null, true);
    } finally {
      db?.close();
    }
  }

  /// Touches `last_accessed_at` for an already-read session (best-effort).
  void touchSession(String account, String host, String session) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;
    final db = _open(account, recreate: false);
    if (db == null) return;
    try {
      db.execute(
        'UPDATE session_meta SET last_accessed_at = ? WHERE host_id = ? AND session_id = ?',
        [_nextStamp(), host, session],
      );
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Drops a database discovered to be corrupt by an isolated reader.
  void deleteCorruptAccount(String account) {
    if (!isSafeSegment(account)) return;
    _closeAndDelete(account);
  }

  static SessionSnapshotEvent? _readSnapshotFromDb(
    LocalSqlite db,
    String host,
    String session, {
    int? maxBytes,
    required int maxTailEvents,
    required int maxTailBytes,
  }) {
    final metaRows = db.query(
      'SELECT header_json, cursor, has_more, projections_json FROM session_meta WHERE host_id = ? AND session_id = ?',
      [host, session],
    );
    if (metaRows.isEmpty) return null;
    final meta = metaRows.first;

    final fetchLimit = maxTailEvents > 0 ? maxTailEvents + 1 : 1;
    final eventRowsDesc = db.query(
      'SELECT event_json, byte_size FROM session_events '
      'WHERE host_id = ? AND session_id = ? ORDER BY seq DESC LIMIT ?',
      [host, session, fetchLimit],
    );

    final effectiveByteCap = maxBytes != null && maxBytes < maxTailBytes ? maxBytes : maxTailBytes;
    final keptDesc = <Map<String, Object?>>[];
    var keptBytes = 0;
    for (final row in eventRowsDesc) {
      if (keptDesc.length >= maxTailEvents) break;
      final size = (row['byte_size'] as int?) ?? 0;
      if (keptDesc.isNotEmpty && keptBytes + size > effectiveByteCap) break;
      keptDesc.add(row);
      keptBytes += size;
    }
    final hasOlderLocal = eventRowsDesc.length > keptDesc.length;

    final headerMap = jsonDecode(meta['header_json'] as String);
    final projMap = jsonDecode(meta['projections_json'] as String);
    if (headerMap is! Map<String, Object?> || projMap is! Map<String, Object?>) return null;

    final records = <Map<String, Object?>>[];
    for (var i = keptDesc.length - 1; i >= 0; i--) {
      final decoded = jsonDecode(keptDesc[i]['event_json'] as String);
      if (decoded is Map<String, Object?>) {
        records.add({'event': decoded});
      }
    }

    final frame = <String, Object?>{
      'type': 'snapshot',
      'header': headerMap,
      'cursor': meta['cursor'] as int,
      'records': records,
      'hasMore': hasOlderLocal || ((meta['has_more'] as int) != 0),
      'projections': projMap,
    };
    final event = parseFollowFrame(session, frame);
    if (event is! SessionSnapshotEvent || event.header.id.isEmpty) return null;
    return event;
  }

  /// Reads one older page of locally persisted events strictly before
  /// [beforeSeq], ordered ascending by `seq`, or returns null if SQLite holds
  /// no older events before [beforeSeq].
  HistoryPage? pageBefore(
    String account,
    String host,
    String session, {
    required int beforeSeq,
    int maxEvents = defaultPageMaxEvents,
    int maxBytes = defaultPageMaxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return null;
    final db = _open(account, recreate: false);
    if (db == null) return null;
    try {
      return _pageBeforeFromDb(
        db,
        host,
        session,
        beforeSeq: beforeSeq,
        maxEvents: maxEvents,
        maxBytes: maxBytes,
      );
    } on Object {
      _closeAndDelete(account);
      return null;
    }
  }

  /// Read-only isolated entry point for `pageBefore` suitable for `Isolate.run`.
  static (HistoryPage?, bool) pageBeforeIsolated(
    String rootPath,
    String account,
    String host,
    String session, {
    required int beforeSeq,
    int maxEvents = defaultPageMaxEvents,
    int maxBytes = defaultPageMaxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) {
      return (null, false);
    }
    final file = File('$rootPath/$account.db');
    if (!file.existsSync()) return (null, false);
    LocalSqlite? db;
    try {
      db = LocalSqlite.open(file.path);
      final versionRows = db.query('PRAGMA user_version');
      final version = (versionRows.firstOrNull?['user_version'] as int?) ?? 0;
      if (version != _schemaVersion) return (null, false);
      final page = _pageBeforeFromDb(
        db,
        host,
        session,
        beforeSeq: beforeSeq,
        maxEvents: maxEvents,
        maxBytes: maxBytes,
      );
      return (page, false);
    } on Object {
      return (null, true);
    } finally {
      db?.close();
    }
  }

  static HistoryPage? _pageBeforeFromDb(
    LocalSqlite db,
    String host,
    String session, {
    required int beforeSeq,
    required int maxEvents,
    required int maxBytes,
  }) {
    final fetchLimit = maxEvents > 0 ? maxEvents + 1 : 1;
    final rowsDesc = db.query(
      'SELECT event_json, byte_size FROM session_events '
      'WHERE host_id = ? AND session_id = ? AND seq < ? ORDER BY seq DESC LIMIT ?',
      [host, session, beforeSeq, fetchLimit],
    );
    if (rowsDesc.isEmpty) return null;

    final keptDesc = <Map<String, Object?>>[];
    var keptBytes = 0;
    for (final row in rowsDesc) {
      if (keptDesc.length >= maxEvents) break;
      final size = (row['byte_size'] as int?) ?? 0;
      if (keptDesc.isNotEmpty && keptBytes + size > maxBytes) break;
      keptDesc.add(row);
      keptBytes += size;
    }
    final hasOlderLocal = rowsDesc.length > keptDesc.length;

    final metaRows = db.query(
      'SELECT has_more FROM session_meta WHERE host_id = ? AND session_id = ?',
      [host, session],
    );
    final metaHasMore = metaRows.isNotEmpty && ((metaRows.first['has_more'] as int) != 0);

    final events = <SessionLogEvent>[];
    for (var i = keptDesc.length - 1; i >= 0; i--) {
      final decoded = jsonDecode(keptDesc[i]['event_json'] as String);
      if (decoded is Map<String, Object?>) {
        events.add(SessionLogEvent.fromJson(decoded));
      }
    }
    if (events.isEmpty) return null;
    return HistoryPage(events, hasOlderLocal || metaHasMore);
  }

  /// Merges an authoritative snapshot into SQLite: upserts metadata and each
  /// event by `seq`, preserving any older events already persisted locally.
  ///
  /// When [snapshot] starts beyond `maxExistingSeq + 1` (e.g. a `snapshotFirst`
  /// window arriving before its gap fill), the disconnected events are buffered
  /// in memory and the persisted `cursor` stays at `existingCursor` until the
  /// gap closes.
  void writeSnapshot(
    String account,
    String host,
    String session,
    SessionSnapshotEvent snapshot, {
    required int maxSessions,
    required int maxBytes,
  }) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;

    final headerJson = maskCredentials(jsonEncode(snapshot.header.toJson()));
    final projJson = maskCredentials(
      jsonEncode({
        'asOfSeq': snapshot.projections.asOfSeq,
        'values': snapshot.projections.values,
      }),
    );
    final encodedEvents = <(SessionLogEvent, String, int)>[];
    var incomingBytes = utf8.encode(headerJson).length + utf8.encode(projJson).length;
    for (final e in snapshot.events) {
      final json = maskCredentials(jsonEncode(e.toJson()));
      final len = utf8.encode(json).length;
      incomingBytes += len;
      if (incomingBytes > maxBytes) return; // oversized snapshot: skip write
      encodedEvents.add((e, json, len));
    }

    final db = _open(account, recreate: true);
    if (db == null) return;
    final stamp = _nextStamp();
    final key = (account, host, session);
    try {
      db.transaction(() {
        final existing = db.query(
          'SELECT cursor, has_more FROM session_meta WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        final boundsRow = db.query(
          'SELECT MIN(seq) AS min_seq, MAX(seq) AS max_seq FROM session_events WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        final minExistingSeq = boundsRow.firstOrNull?['min_seq'] as int?;
        final maxExistingSeq = boundsRow.firstOrNull?['max_seq'] as int?;
        final minIncomingSeq = snapshot.events.isEmpty ? null : snapshot.events.first.seq;

        // Diverged / rebuilt Host log: replace stored events cleanly.
        if (existing.isNotEmpty && snapshot.cursor < (existing.first['cursor'] as int)) {
          _pending.remove(key);
          db.execute('DELETE FROM session_events WHERE host_id = ? AND session_id = ?', [host, session]);
          db.execute(
            '''
            INSERT OR REPLACE INTO session_meta
              (host_id, session_id, header_json, cursor, has_more, projections_json, updated_at, last_accessed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ''',
            [host, session, headerJson, snapshot.cursor, snapshot.hasMore ? 1 : 0, projJson, stamp, stamp],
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
          return;
        }

        // Contiguity guard: if incoming snapshot starts beyond maxExisting + 1,
        // buffer it in memory instead of creating a gap in SQLite or advancing
        // the persisted cursor past the missing range.
        if (existing.isNotEmpty &&
            maxExistingSeq != null &&
            minIncomingSeq != null &&
            minIncomingSeq > maxExistingSeq + 1) {
          _bufferGapEvents(
            key,
            snapshot.events,
            cursor: snapshot.cursor,
            projections: snapshot.projections,
          );
          db.execute(
            'UPDATE session_meta SET header_json = ?, last_accessed_at = ? WHERE host_id = ? AND session_id = ?',
            [headerJson, stamp, host, session],
          );
          return;
        }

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

        var contiguousMax = maxExistingSeq;
        for (final (e, json, len) in encodedEvents) {
          if (contiguousMax == null || e.seq > contiguousMax) contiguousMax = e.seq;
          db.execute(
            '''
            INSERT OR REPLACE INTO session_events
              (host_id, session_id, seq, time_ms, type, event_json, byte_size)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ''',
            [host, session, e.seq, e.time.millisecondsSinceEpoch, e.type, json, len],
          );
        }

        var mergedCursor = existing.isEmpty
            ? snapshot.cursor
            : (snapshot.cursor >= (existing.first['cursor'] as int)
                  ? snapshot.cursor
                  : (existing.first['cursor'] as int));
        var finalProjJson = projJson;

        // Flush any buffered gap events that are now contiguous.
        final flushed = _drainContiguousPending(db, key, host, session, contiguousMax, maxBytes);
        contiguousMax = flushed.contiguousMax;
        if (flushed.allDrained) {
          if (flushed.cursor != null && flushed.cursor! > mergedCursor) {
            mergedCursor = flushed.cursor!;
          }
          if (flushed.projections != null) {
            finalProjJson = maskCredentials(
              jsonEncode({
                'asOfSeq': flushed.projections!.asOfSeq,
                'values': flushed.projections!.values,
              }),
            );
          }
        }
        if (contiguousMax != null && contiguousMax > mergedCursor) {
          mergedCursor = contiguousMax;
        }

        db.execute(
          '''
          INSERT OR REPLACE INTO session_meta
            (host_id, session_id, header_json, cursor, has_more, projections_json, updated_at, last_accessed_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          [host, session, headerJson, mergedCursor, hasMore ? 1 : 0, finalProjJson, stamp, stamp],
        );

        _trimSessionBytes(db, host, session, maxBytes);
        _pruneSessionsLru(db, host, maxSessions);
      });
    } on Object {
      _closeAndDelete(account);
    }
  }

  /// Incrementally appends live events or paged older history into SQLite
  /// without rewriting existing rows. No-op if the session has no metadata yet.
  ///
  /// High-seq events that leave a gap above the persisted `MAX(seq)` are held
  /// in memory until the missing `seq` range arrives, preventing permanent
  /// holes in SQLite.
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

    final stamp = _nextStamp();
    final key = (account, host, session);
    try {
      db.transaction(() {
        final existing = db.query(
          'SELECT cursor, has_more, projections_json FROM session_meta WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        if (existing.isEmpty) return;
        final row = existing.first;
        final boundsRow = db.query(
          'SELECT MIN(seq) AS min_seq, MAX(seq) AS max_seq FROM session_events WHERE host_id = ? AND session_id = ?',
          [host, session],
        );
        final minExistingSeq = boundsRow.firstOrNull?['min_seq'] as int?;
        final maxExistingSeq = boundsRow.firstOrNull?['max_seq'] as int?;

        var nextCursor = row['cursor'] as int;
        final highCandidates = <int, SessionLogEvent>{};
        final existingPending = _pending[key];
        if (existingPending != null) {
          highCandidates.addAll(existingPending.events);
        }

        for (final e in events) {
          if (maxExistingSeq != null && e.seq <= maxExistingSeq) {
            // Older history page (seq < minExistingSeq) or overlap update:
            // persist immediately.
            _insertEventRow(db, host, session, e, maxBytes);
          } else {
            highCandidates[e.seq] = e;
          }
        }

        var contiguousMax = maxExistingSeq;
        final sortedHigh = highCandidates.keys.toList()..sort();
        final remainingGap = <int, SessionLogEvent>{};
        var hitGap = false;
        for (final seq in sortedHigh) {
          final e = highCandidates[seq]!;
          if (!hitGap && (contiguousMax == null || seq <= contiguousMax + 1)) {
            _insertEventRow(db, host, session, e, maxBytes);
            if (contiguousMax == null || seq > contiguousMax) contiguousMax = seq;
          } else {
            hitGap = true;
            if (remainingGap.length < _maxPendingGapEvents) {
              remainingGap[seq] = e;
            }
          }
        }

        String nextProj = row['projections_json'] as String;
        if (remainingGap.isNotEmpty) {
          final buf = _pending.putIfAbsent(key, _PendingGapBuffer.new);
          buf.events
            ..clear()
            ..addAll(remainingGap);
          if (cursor != null && (buf.cursor == null || cursor > buf.cursor!)) {
            buf.cursor = cursor;
          }
          if (projections != null) buf.projections = projections;
          // Only advance persisted cursor up to the contiguous persisted tip.
          if (contiguousMax != null && contiguousMax > nextCursor) {
            nextCursor = contiguousMax;
          }
        } else {
          final drained = _pending.remove(key);
          if (contiguousMax != null && contiguousMax > nextCursor) {
            nextCursor = contiguousMax;
          }
          final targetCursor = cursor ?? drained?.cursor;
          // Guard against advancing cursor over a gap when no events arrived.
          if (targetCursor != null &&
              targetCursor > nextCursor &&
              (contiguousMax == null || targetCursor <= contiguousMax + 1)) {
            nextCursor = targetCursor;
          }
          final targetProj = projections ?? drained?.projections;
          if (targetProj != null) {
            nextProj = maskCredentials(
              jsonEncode({'asOfSeq': targetProj.asOfSeq, 'values': targetProj.values}),
            );
          }
        }

        // Only update has_more when explicitly requested (e.g. loadOlder).
        final int nextHasMore;
        if (hasMore != null) {
          // If we already hold events older than what this call touched, keep
          // the older boundary's has_more unless this call actually prepended
          // older events.
          final prependedOlder =
              minExistingSeq == null || events.any((e) => e.seq < minExistingSeq);
          nextHasMore = prependedOlder ? (hasMore ? 1 : 0) : (row['has_more'] as int);
        } else {
          nextHasMore = row['has_more'] as int;
        }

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

  void _insertEventRow(
    LocalSqlite db,
    String host,
    String session,
    SessionLogEvent e,
    int maxBytes,
  ) {
    final json = maskCredentials(jsonEncode(e.toJson()));
    final len = utf8.encode(json).length;
    if (len > maxBytes) return;
    db.execute(
      '''
      INSERT OR REPLACE INTO session_events
        (host_id, session_id, seq, time_ms, type, event_json, byte_size)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
      [host, session, e.seq, e.time.millisecondsSinceEpoch, e.type, json, len],
    );
  }

  void _bufferGapEvents(
    (String, String, String) key,
    List<SessionLogEvent> events, {
    int? cursor,
    SessionProjections? projections,
  }) {
    final buf = _pending.putIfAbsent(key, _PendingGapBuffer.new);
    for (final e in events) {
      if (buf.events.length >= _maxPendingGapEvents && !buf.events.containsKey(e.seq)) {
        break;
      }
      buf.events[e.seq] = e;
    }
    if (cursor != null && (buf.cursor == null || cursor > buf.cursor!)) {
      buf.cursor = cursor;
    }
    if (projections != null) buf.projections = projections;
  }

  ({int? contiguousMax, bool allDrained, int? cursor, SessionProjections? projections})
  _drainContiguousPending(
    LocalSqlite db,
    (String, String, String) key,
    String host,
    String session,
    int? contiguousMax,
    int maxBytes,
  ) {
    final buf = _pending[key];
    if (buf == null || buf.events.isEmpty) {
      return (contiguousMax: contiguousMax, allDrained: true, cursor: null, projections: null);
    }
    final keys = buf.events.keys.toList()..sort();
    var currentMax = contiguousMax;
    for (final seq in keys) {
      if (currentMax == null || seq <= currentMax + 1) {
        final e = buf.events.remove(seq)!;
        _insertEventRow(db, host, session, e, maxBytes);
        if (currentMax == null || seq > currentMax) currentMax = seq;
      } else {
        break;
      }
    }
    if (buf.events.isEmpty) {
      _pending.remove(key);
      return (
        contiguousMax: currentMax,
        allDrained: true,
        cursor: buf.cursor,
        projections: buf.projections,
      );
    }
    return (contiguousMax: currentMax, allDrained: false, cursor: null, projections: null);
  }

  /// Removes a single session's persisted metadata and events.
  void deleteSession(String account, String host, String session) {
    if (!isSafeSegment(account) || !isSafeSegment(host) || !isSafeSegment(session)) return;
    _pending.remove((account, host, session));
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

  /// Removes all persisted sessions and events for `(account, host)` (e.g.
  /// when a saved SSH host is deleted).
  void deleteHost(String account, String host) {
    if (!isSafeSegment(account) || !isSafeSegment(host)) return;
    _pending.removeWhere((k, _) => k.$1 == account && k.$2 == host);
    final db = _open(account, recreate: false);
    if (db == null) return;
    try {
      db.transaction(() {
        db.execute('DELETE FROM session_events WHERE host_id = ?', [host]);
        db.execute('DELETE FROM session_meta WHERE host_id = ?', [host]);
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
      final json = maskCredentials(jsonEncode(_wireSummary(s)));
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
    final json = maskCredentials(jsonEncode(_wireSummary(summary)));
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

  /// Removes all persisted session summaries for `(account, host)`.
  void deleteHostSummaries(String account, String host) {
    if (!isSafeSegment(account) || !isSafeSegment(host)) return;
    final db = _open(account, recreate: false);
    if (db == null) return;
    try {
      db.execute('DELETE FROM session_summaries WHERE host_id = ?', [host]);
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
    _pending.clear();
    for (final db in _dbs.values) {
      db.close();
    }
    _dbs.clear();
  }

  void _closeAndDelete(String account) {
    _pending.removeWhere((k, _) => k.$1 == account);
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
