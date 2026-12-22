/// Idle automatic conversation sync into the local SQLite store.
///
/// While a remote relay Host is connected, the app is in the foreground, no
/// turn is running and nothing is waiting on an approval or a question, a
/// serial background pass refreshes the most-recently-active conversations
/// into [SessionSnapshotCache] (SQLite) using each session's stored `cursor`
/// as `WatchOptions.afterSeq`.
///
/// Each session runs on a bounded per-session budget (`8s`) and yields the
/// instant the user opens that session, a turn starts on the host, or the app
/// leaves the foreground. Sessions whose host cursor is no newer than SQLite
/// are skipped without disk writes.
library;

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pets/pet_signals.dart' show petSignalsProvider;
import 'connection_state.dart' show HostConnection, activeConnectionProvider;
import 'drawer_view_state.dart' show drawerScopeProvider;
import 'hosts_state.dart' show activeHostProvider, relayAccountProvider;
import 'notify_state.dart' show appForegroundProvider;
import 'persistence_scope.dart' show persistenceAccountFor;
import 'session_snapshot_cache.dart';
import 'sessions_state.dart' show currentSessionProvider;

/// The sessions a background sync pass should refresh, in the order to fetch
/// them. Returns empty when any gate fails or nothing is left to do.
List<String> idleSyncTargets({
  required bool connected,
  required bool foreground,
  required bool anyRunOnHost,
  required bool anyPendingOnHost,
  required List<String> recentSessionIds,
  required Set<String> cachedSessionIds,
  required Set<String> viewedSessions,
  DateTime? lastSync,
  required DateTime now,
  required Duration throttle,
  required int limit,
}) {
  if (!connected || !foreground) return const [];
  if (anyRunOnHost || anyPendingOnHost) return const [];
  if (lastSync != null && now.difference(lastSync) < throttle) return const [];
  return [
    for (final id in recentSessionIds)
      if (!cachedSessionIds.contains(id) && !viewedSessions.contains(id)) id,
  ].take(limit).toList();
}

/// Whether a background pass should persist a session's resync snapshot, given
/// the newest seq already stored for it (null: not yet stored) and the host's
/// newest seq. A store that is already current is left alone.
bool idleSyncPull({required int? storedNewestSeq, required int hostNewestSeq}) =>
    storedNewestSeq == null || storedNewestSeq < hostNewestSeq;

/// The throttle a pass must wait before the next.
const idleSyncThrottle = Duration(minutes: 5);

/// How many sessions one pass refreshes, newest first.
const idleSyncLimit = 10;

/// One session's outcome from the pass.
enum IdleSyncOutcome {
  /// The snapshot is no newer than SQLite; nothing was written.
  upToDate,

  /// SQLite was updated (incrementally appended, or written on first sync /
  /// host log rebuild).
  saved,

  /// The first frame never arrived within [IdleSyncPass.sessionBudget].
  budgetExhausted,
}

/// A serial background sync pass over a fixed list of session IDs.
class IdleSyncPass {
  IdleSyncPass(
    this._cache,
    this._client, {
    required this.accountId,
    required this.hostId,
    this.now = DateTime.now,
    this.sessionBudget = IdleSyncPass.budgetDefault,
  });

  static const budgetDefault = Duration(seconds: 8);

  final SessionSnapshotCache _cache;
  final DshClient _client;
  final String accountId;
  final String hostId;
  final DateTime Function() now;
  final Duration sessionBudget;

  DateTime? _lastSync;
  bool _running = false;

  DateTime? get lastSync => _lastSync;

  Future<List<IdleSyncOutcome>> run(
    List<String> targets, {
    bool Function(String sessionId)? yields,
  }) async {
    if (_running || targets.isEmpty) return const [];
    _running = true;
    _lastSync = now();
    final outcomes = <IdleSyncOutcome>[];
    try {
      for (final sessionId in targets) {
        if (yields?.call(sessionId) == true) break;
        outcomes.add(await _pullOne(sessionId));
      }
      return outcomes;
    } finally {
      _running = false;
    }
  }

  Future<IdleSyncOutcome> _pullOne(String sessionId) async {
    final stored = await _cache.read(accountId, hostId, sessionId);
    DshEvent? frame;
    try {
      final hasStored = stored != null && stored.cursor >= 0;
      final stream = _client.watch(
        sessionId,
        options: WatchOptions(
          assistantStream: false,
          activate: false,
          snapshotFirst: false,
          afterSeq: hasStored ? stored.cursor : null,
          turnWindow: hasStored ? const TurnWindow(1, 1) : const TurnWindow(15, 2),
          maxMessages: hasStored ? 20 : 200,
        ),
      );
      frame = await stream.firstWhere((e) => e is SessionSnapshotEvent).timeout(sessionBudget);
    } on Object {
      return IdleSyncOutcome.budgetExhausted;
    }
    final snapshot = frame as SessionSnapshotEvent;
    if (!snapshot.isResync) {
      // First sync for this session, or host log rebuilt below stored cursor.
      await _cache.write(accountId, hostId, sessionId, snapshot);
      return IdleSyncOutcome.saved;
    }
    if (!idleSyncPull(storedNewestSeq: stored?.cursor, hostNewestSeq: snapshot.cursor)) {
      return IdleSyncOutcome.upToDate;
    }
    await _cache.appendEvents(
      accountId,
      hostId,
      sessionId,
      snapshot.events,
      cursor: snapshot.cursor,
      projections: snapshot.projections,
    );
    return IdleSyncOutcome.saved;
  }
}

class IdleSyncController extends Notifier<bool> {
  IdleSyncPass? _pass;
  bool _passRunning = false;

  @override
  bool build() {
    ref.watch(activeHostProvider);
    ref.watch(activeConnectionProvider);
    ref.watch(relayAccountProvider);
    ref.watch(appForegroundProvider);
    ref.watch(petSignalsProvider);
    ref.watch(drawerScopeProvider);
    ref.watch(currentSessionProvider);
    state = _passRunning;
    _evaluate();
    return state;
  }

  void _evaluate() {
    if (_passRunning) return;
    final host = ref.read(activeHostProvider);
    final accountId = persistenceAccountFor(
      host,
      relayAccountId: ref.read(relayAccountProvider).value?.user?.id,
    );
    if (accountId == null) return;

    final conn = ref.read(activeConnectionProvider);
    if (conn is! AsyncData<HostConnection?> || conn.value == null) return;
    final client = conn.value!.client;
    final foreground = ref.read(appForegroundProvider);
    final signals = ref.read(petSignalsProvider);
    final drawer = ref.read(drawerScopeProvider);
    final current = ref.read(currentSessionProvider);
    final recents = drawer?.sessions.map((s) => s.sessionId).toList() ?? const <String>[];
    final targets = idleSyncTargets(
      connected: client.mux.state == DshConnectionState.connected,
      foreground: foreground,
      anyRunOnHost: signals.runs.isNotEmpty,
      anyPendingOnHost: signals.pending.isNotEmpty,
      recentSessionIds: recents,
      cachedSessionIds: const {},
      viewedSessions: current == null ? const {} : {current},
      lastSync: _pass?.lastSync,
      now: DateTime.now(),
      throttle: idleSyncThrottle,
      limit: idleSyncLimit,
    );
    if (targets.isEmpty) return;

    _passRunning = true;
    state = true;
    unawaited(
      _runPass(accountId, host.id, client, targets).whenComplete(() {
        _passRunning = false;
        if (ref.mounted) state = false;
      }),
    );
  }

  Future<void> _runPass(String accountId, String hostId, DshClient client, List<String> targets) async {
    final SessionSnapshotCache cache;
    try {
      cache = await ref.read(sessionSnapshotCacheProvider.future);
    } on Object {
      return;
    }
    if (!ref.mounted) return;
    final pass = _pass = IdleSyncPass(cache, client, accountId: accountId, hostId: hostId);
    await pass.run(
      targets,
      yields: (id) =>
          !ref.mounted ||
          !ref.read(appForegroundProvider) ||
          ref.read(currentSessionProvider) == id ||
          ref.read(petSignalsProvider).runs.isNotEmpty,
    );
  }
}

final idleSyncControllerProvider = NotifierProvider<IdleSyncController, bool>(IdleSyncController.new);
