import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../update/ios_checker.dart';
import '../update/version.dart';
import 'update_state.dart';

/// Independent Riverpod state for iOS App Store update checks.
class IosUpdateState {
  const IosUpdateState({
    this.loaded = false,
    this.autoCheck = true,
    this.check = UpdateCheckPhase.idle,
    this.latest,
    this.skippedKey,
    this.lastCheckedAt,
  });

  final bool loaded;
  final bool autoCheck;
  final UpdateCheckPhase check;
  final IosReleaseInfo? latest;
  final String? skippedKey;
  final DateTime? lastCheckedAt;

  bool get hasUpdate => latest != null;
  bool get isSkipped => latest != null && skippedKey == latest!.skipKey;

  IosUpdateState copyWith({
    bool? loaded,
    bool? autoCheck,
    UpdateCheckPhase? check,
    IosReleaseInfo? Function()? latest,
    String? Function()? skippedKey,
    DateTime? Function()? lastCheckedAt,
  }) => IosUpdateState(
    loaded: loaded ?? this.loaded,
    autoCheck: autoCheck ?? this.autoCheck,
    check: check ?? this.check,
    latest: latest != null ? latest() : this.latest,
    skippedKey: skippedKey != null ? skippedKey() : this.skippedKey,
    lastCheckedAt: lastCheckedAt != null ? lastCheckedAt() : this.lastCheckedAt,
  );
}

final iosUpdateCheckerProvider = Provider<IosUpdateChecker>(
  (ref) => IosUpdateChecker(http: ref.watch(updateHttpProvider)),
);

class IosUpdateController extends Notifier<IosUpdateState> {
  static const _autoKey = 'ios_update_auto_check';
  static const _skippedKey = 'ios_update_skipped_version';
  static const _checkedKey = 'ios_update_last_checked_ms';
  static const _autoInterval = Duration(hours: 24);

  SharedPreferences? _prefs;
  late Future<void> _loading;

  Future<void> get ready => _loading;

  @override
  IosUpdateState build() {
    _loading = _load();
    return const IosUpdateState();
  }

  Future<void> _load() async {
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return;
    }
    if (!ref.mounted) return;
    _prefs = prefs;
    final checkedMs = prefs.getInt(_checkedKey);
    state = state.copyWith(
      loaded: true,
      autoCheck: prefs.getBool(_autoKey) ?? true,
      skippedKey: () => prefs.getString(_skippedKey),
      lastCheckedAt: () => checkedMs == null ? null : DateTime.fromMillisecondsSinceEpoch(checkedMs),
    );
  }

  Future<AppVersion> _installedVersion() async {
    final controller = ref.read(appUpdateProvider.notifier);
    await controller.ready;
    return ref.read(appUpdateProvider).current;
  }

  Future<UpdateCheckPhase> check() async {
    await _loading;
    if (!ref.mounted) return UpdateCheckPhase.unavailable;
    if (state.check == UpdateCheckPhase.checking) return state.check;
    state = state.copyWith(check: UpdateCheckPhase.checking);
    final installed = await _installedVersion();
    if (!ref.mounted) return UpdateCheckPhase.unavailable;
    final outcome = await ref.read(iosUpdateCheckerProvider).check(installed);
    if (!ref.mounted) return UpdateCheckPhase.unavailable;
    final now = ref.read(updateClockProvider)();
    switch (outcome) {
      case IosCheckAvailable(:final release):
        unawaited(_prefs?.setInt(_checkedKey, now.millisecondsSinceEpoch));
        state = state.copyWith(
          check: UpdateCheckPhase.available,
          latest: () => release,
          lastCheckedAt: () => now,
        );
        return UpdateCheckPhase.available;
      case IosCheckUpToDate():
        unawaited(_prefs?.setInt(_checkedKey, now.millisecondsSinceEpoch));
        state = state.copyWith(
          check: UpdateCheckPhase.upToDate,
          latest: () => null,
          lastCheckedAt: () => now,
        );
        return UpdateCheckPhase.upToDate;
      case IosCheckUnavailable():
        state = state.copyWith(check: UpdateCheckPhase.unavailable);
        return UpdateCheckPhase.unavailable;
    }
  }

  /// Runs the daily automatic check; returns true when there is a newer version
  /// that the user has not skipped.
  Future<bool> autoCheckIfDue() async {
    await _loading;
    if (!ref.mounted || !state.loaded || !state.autoCheck) return false;
    final now = ref.read(updateClockProvider)();
    final last = state.lastCheckedAt;
    if (last != null && now.difference(last) < _autoInterval) {
      return state.hasUpdate && !state.isSkipped;
    }
    final phase = await check();
    if (!ref.mounted || phase != UpdateCheckPhase.available) return false;
    return state.hasUpdate && !state.isSkipped;
  }

  Future<void> skipCurrent() async {
    final latest = state.latest;
    if (latest == null) return;
    final key = latest.skipKey;
    state = state.copyWith(skippedKey: () => key);
    await _prefs?.setString(_skippedKey, key);
  }

  Future<void> setAutoCheck(bool enabled) async {
    state = state.copyWith(autoCheck: enabled);
    await _prefs?.setBool(_autoKey, enabled);
  }
}

final iosUpdateProvider = NotifierProvider<IosUpdateController, IosUpdateState>(IosUpdateController.new);
