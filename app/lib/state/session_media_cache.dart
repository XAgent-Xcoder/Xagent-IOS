/// Per-account local byte cache for session image attachments (`session/attachment`).
///
/// Isolation is by path: `root/<account>/<host>/<session>/<id>.bin`.
/// Switching accounts reads a different directory; `clearAccount` removes the
/// entire account directory on logout; `deleteSession` drops a deleted
/// conversation's cached images. A per-account byte budget evicts least-recently-
/// modified files so long-lived sessions cannot fill phone storage.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'local_session_store.dart';

final sessionMediaCacheProvider = FutureProvider<SessionMediaCache>((ref) async {
  final base = await getApplicationSupportDirectory();
  return SessionMediaCache(Directory('${base.path}/media-cache'));
});

class SessionMediaCache {
  SessionMediaCache(
    this.root, {
    this.maxFileBytes = 20 * 1024 * 1024,
    this.maxAccountBytes = 256 * 1024 * 1024,
  });

  final Directory root;

  /// Hard cap for a single cached image (matches `maxImageBytes`).
  final int maxFileBytes;

  /// Per-account total disk budget; oldest files are evicted when exceeded.
  final int maxAccountBytes;

  Future<Uint8List?> read(String account, String host, String session, String attachmentId) async {
    if (!_validScope(account, host, session) || attachmentId.isEmpty) return null;
    final file = _file(account, host, session, attachmentId);
    try {
      if (!await file.exists()) return null;
      final length = await file.length();
      if (length <= 0 || length > maxFileBytes) return null;
      final bytes = await file.readAsBytes();
      try {
        await file.setLastModified(DateTime.now());
      } on FileSystemException {
        // Best-effort LRU touch.
      }
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> write(String account, String host, String session, String attachmentId, Uint8List bytes) async {
    if (!_validScope(account, host, session) || attachmentId.isEmpty) return;
    if (bytes.isEmpty || bytes.length > maxFileBytes || bytes.length > maxAccountBytes) return;
    final file = _file(account, host, session, attachmentId);
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } on FileSystemException {
      return;
    }
    await _pruneAccount(account, keepPath: file.path);
  }

  Future<void> deleteSession(String account, String host, String session) async {
    if (!_validScope(account, host, session)) return;
    final dir = Directory('${root.path}/$account/$host/$session');
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  Future<void> deleteHost(String account, String host) async {
    if (!LocalSessionStore.isSafeSegment(account) || !LocalSessionStore.isSafeSegment(host)) return;
    final dir = Directory('${root.path}/$account/$host');
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  Future<void> clearAccount(String account) async {
    if (!LocalSessionStore.isSafeSegment(account)) return;
    final dir = Directory('${root.path}/$account');
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  Future<void> _pruneAccount(String account, {required String keepPath}) async {
    final accountDir = Directory('${root.path}/$account');
    try {
      if (!await accountDir.exists()) return;
      final entries = <(File, int, DateTime)>[];
      var total = 0;
      await for (final entity in accountDir.list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.bin')) continue;
        try {
          final stat = await entity.stat();
          total += stat.size;
          entries.add((entity, stat.size, stat.modified));
        } on FileSystemException {
          continue;
        }
      }
      if (total <= maxAccountBytes) return;
      entries.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (file, size, _) in entries) {
        if (total <= maxAccountBytes) break;
        if (file.path == keepPath) continue;
        try {
          await file.delete();
          total -= size;
        } on FileSystemException {
          continue;
        }
      }
    } on FileSystemException {
      return;
    }
  }

  File _file(String account, String host, String session, String attachmentId) {
    final safeName = LocalSessionStore.isSafeSegment(attachmentId)
        ? attachmentId
        : sha256.convert(utf8.encode(attachmentId)).toString();
    return File('${root.path}/$account/$host/$session/$safeName.bin');
  }

  static bool _validScope(String account, String host, String session) =>
      LocalSessionStore.isSafeSegment(account) &&
      LocalSessionStore.isSafeSegment(host) &&
      LocalSessionStore.isSafeSegment(session);
}
