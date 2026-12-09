import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachments.dart';

/// What is in the composer of one conversation and not sent yet.
class ChatDraft {
  const ChatDraft({this.text = '', this.attachments = const [], required this.updatedAt});

  final String text;
  final List<DraftAttachment> attachments;
  final DateTime updatedAt;
}

class DraftState {
  const DraftState({this.drafts = const {}, this.loaded = false});

  /// By session id; `new` is the new-chat screen.
  final Map<String, ChatDraft> drafts;

  /// The saved texts are in (they arrive a moment after launch).
  final bool loaded;
}

/// Composer drafts per conversation. The text of the latest 30 survives a
/// restart; attachments only live as long as the app.
class DraftStore extends Notifier<DraftState> {
  static const preferenceKey = 'chat_drafts_v1';
  static const limit = 30;

  Timer? _write;
  final _forgotten = <String>{};
  late Future<void> _restored;

  /// A keystroke that does not cross the empty↔non-empty boundary lands here
  /// only; `state.drafts` is not touched, so providers watching the map don't
  /// recompute. Flushed to state on `flush()` (the 400ms debounce fires).
  final _pending = <String, ({String text, List<DraftAttachment> attachments, DateTime updatedAt})>{};

  /// The live draft for [key], merging the keystroke buffer over the committed
  /// state. Use this (not `state.drafts`) when you need the text that was typed
  /// most recently, even if the 400ms debounce has not fired yet.
  ChatDraft? currentDraft(String key) {
    final pending = _pending[key];
    if (pending != null) {
      return ChatDraft(text: pending.text, attachments: pending.attachments, updatedAt: pending.updatedAt);
    }
    return state.drafts[key];
  }

  @override
  DraftState build() {
    // Drain the keystroke buffer on dispose so the last 400ms of typing is
    // not lost when the provider is torn down mid-session.
    ref.onDispose(() {
      _write?.cancel();
      if (_pending.isNotEmpty) unawaited(flush());
    });
    _restored = _restore();
    return const DraftState();
  }

  Future<void> _restore() async {
    final restored = <String, ChatDraft>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(preferenceKey);
      if (raw != null) {
        for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) {
          restored[key as String] = ChatDraft(
            text: value['t'] as String,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(value['at'] as int),
          );
        }
      }
    } catch (_) {
      // No preferences backend (tests) or an unreadable value: start empty.
    }
    if (!ref.mounted) return;
    // Anything typed before the load finished wins.
    state = DraftState(
      drafts: _latest({...restored, ...state.drafts}..removeWhere((key, _) => _forgotten.contains(key))),
      loaded: true,
    );
  }

  Map<String, ChatDraft> _latest(Map<String, ChatDraft> drafts) {
    final entries = drafts.entries.toList()..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    return Map.unmodifiable(Map.fromEntries(entries.take(limit)));
  }

  /// Whether this save must reach `state` immediately, or can wait in
  /// `_pending` for the 400ms flush. The text crossing empty↔non-empty is the
  /// flood boundary and every attachment change is discrete, so both sync now;
  /// a same-attachment, already-non-empty text change (typing the 2nd..n-th
  /// character) is deferred. That collapses per-keystroke state writes to one
  /// per empty↔non-empty transition plus attachment ops, and a read of
  /// `state.drafts` never sees a missing first character or a stale attachment
  /// count.
  bool _mustSync(String key, String text, List<DraftAttachment> attachments) {
    final current = state.drafts[key];
    final wasTextEmpty = current?.text.isEmpty ?? true;
    final nowTextEmpty = text.isEmpty;
    if (wasTextEmpty != nowTextEmpty) return true;
    final currentAttachments = current?.attachments ?? const <DraftAttachment>[];
    if (attachments.length != currentAttachments.length) return true;
    for (var i = 0; i < attachments.length; i++) {
      if (attachments[i] != currentAttachments[i]) return true;
    }
    return false;
  }

  /// Empty text and no attachments drops the slot.
  /// Keystrokes that do not cross the empty↔non-empty boundary and do not add
  /// or remove an attachment go only to `_pending`; `state` is updated (and
  /// the write debounced) on the boundary, an attachment change, or when the
  /// 400ms debounce fires, so per-keystroke map clones and sorts are avoided.
  void save(String key, String text, List<DraftAttachment> attachments) {
    if (_forgotten.contains(key)) return;
    // No change since the last save (same text and same attachments): the
    // 400ms debounce timer is the only thing that could still be pending, so
    // just let it run. No map clone, no sort, no state emit.
    final live = currentDraft(key);
    if (live != null && live.text == text && _attachmentsEqual(live.attachments, attachments)) return;
    final nowEmpty = text.isEmpty && attachments.isEmpty;
    if (!nowEmpty) {
      _pending[key] = (text: text, attachments: List.unmodifiable(attachments), updatedAt: DateTime.now());
    } else {
      _pending.remove(key);
    }
    if (_mustSync(key, text, attachments)) _syncState(key);
    _write?.cancel();
    _write = Timer(const Duration(milliseconds: 400), () => unawaited(flush()));
  }

  static bool _attachmentsEqual(List<DraftAttachment> a, List<DraftAttachment> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _syncState(String key) {
    if (_forgotten.contains(key)) return;
    final pending = _pending[key];
    final next = {...state.drafts};
    if (pending == null) {
      next.remove(key);
    } else {
      next[key] = ChatDraft(text: pending.text, attachments: pending.attachments, updatedAt: pending.updatedAt);
    }
    state = DraftState(drafts: _latest(next), loaded: state.loaded);
    // The buffer has reached state: clear it so the next keystroke starts
    // from a clean slate and _mustSync doesn't compare against stale state.
    _pending.remove(key);
  }

  void clear(String key) => save(key, '', const []);

  /// A deleted session cannot regain a draft through a late preferences load
  /// or the outgoing chat screen's save-on-selection/dispose callback.
  void forget(String key) {
    _forgotten.add(key);
    _pending.remove(key);
    state = DraftState(drafts: Map.unmodifiable({...state.drafts}..remove(key)), loaded: state.loaded);
    _write?.cancel();
    _write = Timer(const Duration(milliseconds: 400), () => unawaited(flush()));
  }

  /// Writes the texts now (also done 400 ms after the last change).
  /// Drains the pending keystroke buffer into state in a single pass before
  /// persisting, so nothing typed in the last 400 ms is lost.
  Future<void> flush() async {
    _write?.cancel();
    _write = null;
    // Writing before the saved drafts are in would drop them.
    await _restored;
    if (!ref.mounted) return;
    if (_pending.isNotEmpty) {
      final next = {...state.drafts};
      for (final entry in _pending.entries) {
        final (:text, :attachments, :updatedAt) = entry.value;
        if (text.isEmpty && attachments.isEmpty) {
          next.remove(entry.key);
        } else {
          next[entry.key] = ChatDraft(text: text, attachments: attachments, updatedAt: updatedAt);
        }
      }
      state = DraftState(drafts: _latest(next), loaded: state.loaded);
      _pending.clear();
    }
    final json = jsonEncode({
      for (final MapEntry(:key, :value) in state.drafts.entries)
        if (value.text.isNotEmpty) key: {'t': value.text, 'at': value.updatedAt.millisecondsSinceEpoch},
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(preferenceKey, json);
    } catch (_) {}
  }
}

final draftStoreProvider = NotifierProvider<DraftStore, DraftState>(DraftStore.new);
