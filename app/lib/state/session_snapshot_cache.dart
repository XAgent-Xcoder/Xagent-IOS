/// App-owned local cache of a session's authoritative follow snapshot.
///
/// The cold-start window (T0→T4) has no `DshClient` yet — `chat_state.dart`
/// returns `_retained(loading: false)` while `client == null`. This store is
/// what fills that first screen with the previous run's recent renderable
/// content: `write` persists the snapshot's wire frame (header, cursor,
/// records, hasMore, projections) once per fresh snapshot; `read` returns the
/// frame for `parseFollowFrame` to decode and apply as a replacement snapshot.
///
/// Live parts (running, pendingApprovals, pendingQuestions, activeAttempt) are
/// deliberately absent from the stored frame — `_retained` does not read them,
/// so a cold start shows history with no spinner and no stale approval cards.
/// The fresh Host snapshot replaces the cache outright (transcript clears the
/// log on a non-resync snapshot).
///
/// Isolation is by path: `root/<account>/<host>/<session>.json`. Switching
/// accounts changes the directory; `clearAccount` removes it on logout. A per-
/// account LRU index bounds the number of cached sessions; a size guard skips
/// writing an oversized snapshot (it reads null, degrading to the no-cache
/// first screen) so a multi-MB inline payload never slows cold-start decode.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Encodes a snapshot's wire frame to UTF-8 bytes. Top-level so it can cross
/// the isolate boundary inside [Isolate.run]. [frame] is the pure JSON map from
/// `SessionSnapshotEvent.toJson()` — never the event itself, whose
/// `followEpoch.generation` is statically `Object?` and not guaranteed sendable.
Uint8List _encodeSnapshotFrame(Map<String, Object?> frame) =>
    utf8.encode(jsonEncode(frame));

/// The local snapshot cache behind the cold-start first screen. Rooted in the
/// App's private support directory; tests override it with a temp directory.
/// Lives here (not chat_state) so the logout cleanup in hosts_state can reach
/// it without a dependency cycle.
final sessionSnapshotCacheProvider = FutureProvider<SessionSnapshotCache>((ref) async {
  final base = await getApplicationSupportDirectory();
  return SessionSnapshotCache(Directory('${base.path}/snapshot-cache'));
});

/// A read returns the snapshot already parsed and validated, or null on a
/// miss, a read that decodes to nothing, or a file truncated mid-write.
typedef CachedSnapshot = SessionSnapshotEvent?;

class SessionSnapshotCache {
  SessionSnapshotCache(this.root, {this.maxSessions = 64, this.maxBytes = 2 * 1024 * 1024});

  final Directory root;

  /// LRU cap on how many sessions one (account, host) keeps cached.
  final int maxSessions;

  /// Hard cap on one session's stored bytes; larger snapshots are not written.
  final int maxBytes;

  Future<CachedSnapshot> read(String account, String host, String session) async {
    if (!_safeSegment(account) || !_safeSegment(host) || !_safeSegment(session)) return null;
    final file = _file(account, host, session);
    Map<String, Object?>? frame;
    try {
      if (await file.exists()) {
        // Size guard against the file's byte length, not a re-encoded string copy.
        if (await file.length() > maxBytes) return null;
        final text = await file.readAsString();
        final decoded = jsonDecode(text);
        if (decoded is Map<String, Object?>) frame = decoded;
      }
    } on FormatException {
      // Truncated or corrupt: treat as a miss, never throw into the cold path.
      return null;
    }
    if (frame == null) return null;
    // The frame must actually be a usable snapshot, not stale junk.
    final event = parseFollowFrame(session, frame);
    if (event is! SessionSnapshotEvent || event.header.id.isEmpty) return null;
    return event;
  }

  Future<void> write(String account, String host, String session, SessionSnapshotEvent snapshot) async {
    if (!_safeSegment(account) || !_safeSegment(host) || !_safeSegment(session)) return;
    final frame = snapshot.toJson();
    final bytes = await Isolate.run(() => _encodeSnapshotFrame(frame));
    if (bytes.length > maxBytes) return; // oversized: skip, read degrades to null
    final file = _file(account, host, session);
    try {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } on FileSystemException {
      return; // best-effort cache; a write failure just means no cold first screen
    }
    await _pruneIndex(account, host, session);
  }

  /// Removes every cached snapshot for [account] (the logout cleanup).
  Future<void> clearAccount(String account) async {
    if (!_safeSegment(account)) return;
    final directory = Directory('${root.path}/$account');
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  File _file(String account, String host, String session) =>
      File('${root.path}/$account/$host/$session.json');

  /// The per-(account, host) LRU index: a sorted list of session ids, oldest
  /// first. Written atomically like the snapshots themselves.
  File _indexFile(String account, String host) => File('${root.path}/$account/$host/.index.json');

  Future<List<String>> _readIndex(String account, String host) async {
    final file = _indexFile(account, host);
    try {
      if (!await file.exists()) return [];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded.whereType<String>().toList();
    } on FormatException {
      return [];
    } on FileSystemException {
      // The index vanished between exists() and read(); a read is a no-op miss.
      return [];
    }
  }

  Future<void> _writeIndex(String account, String host, List<String> sessions) async {
    try {
      await _indexFile(account, host).parent.create(recursive: true);
      await _indexFile(account, host).writeAsString(jsonEncode(sessions), flush: true);
    } on FileSystemException {
      return;
    }
  }

  /// Reorders [session] to the front and evicts the tail past [maxSessions].
  Future<void> _pruneIndex(String account, String host, String session) async {
    final index = await _readIndex(account, host);
    index.remove(session);
    index.add(session);
    while (index.length > maxSessions) {
      final victim = index.removeAt(0);
      try {
        await _file(account, host, victim).delete();
      } on FileSystemException {
        // Already gone; the index entry is what matters.
      }
    }
    await _writeIndex(account, host, index);
  }

  static bool _safeSegment(String value) =>
      value.isNotEmpty && value.length <= 128 && !value.contains('/') && !value.contains('\\') && value != '.' && value != '..';
}
