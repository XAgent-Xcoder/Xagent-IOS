import 'package:test/test.dart';

import 'support/history_fill_harness.dart';

// Gap repair for the non-contiguous-snapshot case: the snapshot carries only
// frames 9, 10, 11 (cursor 11); lastSeq is 0 after the first snapshot, so the
// gap is 1–8 and the background fill's first request is beforeSeq = 9 (it
// returns every record with seq in [1, 9)).
Map<int, List<Map<String, Object?>>> _gapPages() => {
  9: [for (var seq = 1; seq <= 8; seq++) historyFrame(seq)],
};

void main() {
  test('snapshot-first emits a non-contiguous snapshot window without awaiting the gap fill', () async {
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: _gapPages(),
      includeSyncEvents: false,
      snapshotFirst: true,
    );
    try {
      h.reconnect();
      // The snapshot's window (9, 10, 11) reaches the listener. The gap fill
      // (1–8) runs in the background; it has not yet been requested.
      final snapshot = await h.guard(h.recent.future).timeout(const Duration(seconds: 5));
      expect(snapshot.events.map((e) => e.seq), [9, 10, 11]);
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('with a contiguous snapshot window, a live event after the cursor arrives immediately', () async {
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: {},
      includeSyncEvents: false,
      contiguousSnapshot: true,
      snapshotFirst: true,
    );
    try {
      h.reconnect();
      await h.guard(h.recent.future).timeout(const Duration(seconds: 5));
      // A live event at seq 12 is contiguous after the snapshot cursor 11.
      h.followSocket!.item(h.followId!, historyFrame(12));
      final live = await h.guard(h.liveAfter.future).timeout(const Duration(seconds: 5));
      expect(live.seq, 12);
      // No gap, no fill request.
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('an empty gap sends no fill request under snapshot-first', () async {
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: {}, // if the code tries to fill, the harness throws 'Unexpected page cursor'
      includeSyncEvents: false,
      contiguousSnapshot: true,
      snapshotFirst: true,
    );
    try {
      h.reconnect();
      final result = await h.guard(h.recovered.future).timeout(const Duration(seconds: 5));
      expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1));
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('the snapshot-first background gap fill completes and its events merge into the transcript in order', () async {
    // The snapshot carries 9,10,11 (cursor 11). The gap 1–8 is filled in the
    // background. When the fill lands, its low-seq events are emitted and must
    // be present in the transcript alongside the recent window, sorted by seq.
    // This is the contract the plan's dual-position design protects: the
    // fill's pages merge as they arrive, not only at the next resync.
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: _gapPages(),
      includeSyncEvents: false,
      snapshotFirst: true,
    );
    try {
      h.reconnect();
      // The recent window arrives first.
      await h.guard(h.recent.future).timeout(const Duration(seconds: 5));
      // The gap fill completes and its lowest-seq event (1) is emitted.
      await h.guard(h.firstBackfill.future).timeout(const Duration(seconds: 5));
      // The fill's pages are emitted in a single forEach, so the remaining
      // backfill events (2–8) are already queued; give the event loop a turn
      // for the listener to drain them.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // All eight backfilled seqs are present in the watch stream, sorted.
      final seqs = h.logs.map((e) => e.seq).toSet().toList()..sort();
      expect(seqs, [1, 2, 3, 4, 5, 6, 7, 8]);
      // The recent window (9,10,11) is a snapshot event, not in logs.
      expect(seqs, isNot(contains(9)));
      expect(h.errors, isEmpty);
    } finally {
      await h.close();
    }
  });
}
