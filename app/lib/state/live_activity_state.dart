// Keeps the live activity (lib/notify/live_activity.dart) fed: the global pet
// state in words, pushed to `dsh/notify` whenever it changes.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../notify/live_activity.dart';
import '../pets/pet_signals.dart';
import '../pets/pet_state.dart';
import 'notify_state.dart';

export '../notify/live_activity.dart';

/// Titles seen running or focused, so a finished conversation keeps its name.
final _liveTitlesProvider = Provider<Map<PetTarget, String>>((ref) => <PetTarget, String>{});

/// Start times seen running, so a finished conversation keeps its run's
/// identity (its sinceMs) once the run drops off the runs list.
final _liveSincesProvider = Provider<Map<PetTarget, DateTime?>>((ref) => <PetTarget, DateTime?>{});

/// What the live activity shows now; null: nothing. Reads the pet's own
/// signals, so it sees exactly what the pet sees.
final liveActivityProvider = Provider<LiveActivity?>((ref) {
  final signals = ref.watch(petSignalsProvider);
  final titles = ref.watch(_liveTitlesProvider);
  final sinces = ref.watch(_liveSincesProvider);
  learnLiveTitles(titles, signals.runs, focus: signals.focus);
  learnLiveSinces(sinces, signals.runs);
  final prefs = ref.watch(notifyPrefsProvider);
  return liveActivityOf(
    pet: ref.watch(petStateProvider),
    runs: signals.runs,
    pending: signals.pending,
    focus: signals.focus,
    titles: titles,
    sinces: sinces,
    showDone: prefs.done,
    showFailed: prefs.failed,
  );
});

/// What `dsh/notify` is told: off with notifications or the switch, else the
/// activity and the pet whose pictures it uses.
final livePushProvider = Provider<LivePush>((ref) {
  final enabled = ref.watch(notifyPrefsProvider.select((p) => p.enabled && p.live));
  return LivePush(
    enabled: enabled,
    packId: ref.watch(petStateProvider.select((s) => s.packId == noPetId ? null : s.packId)),
    activity: enabled ? ref.watch(liveActivityProvider) : null,
  );
});

/// Watch it to keep the live activity fed (with the pet overlay's bridge, in
/// both 原生 and 网页 modes). Equal pushes are not sent twice.
///
/// TEMPORARY（生命周期：灵动岛 Host 卡隔离测试结束后移除本 early-return，恢复原推送）：
/// 一期宠物卡与二期 Host 任务卡共用 LiveActivityManager 的同一个 currentRunRef。
/// 正常关闭宠物卡（livePushProvider 的 enabled=false / activity=null）会让
/// planLiveActivity 走到 .end / noPetState 分支，把当时正显示的 **Host 任务卡**
/// 一并 end 掉——正好误杀被测对象。因此这里直接让一期桥不再调 channel.live()：
/// noPetState 保持 false、pending 保持 nil，reconcileOnForeground 对 Host 卡不产生
/// 任何本地路径的副作用，也不再新建宠物卡。宠物叠层（App 内小动画）是独立链路，不受影响。
final liveActivityBridgeProvider = Provider<void>((ref) {
  // TEMPORARY: kill the phase-1 pet-card push for Host-card isolation testing.
  ref.listen<LivePush>(livePushProvider, (previous, next) {
    return; // do NOT call channel.live(next) — see doc above.
    // unawaited(ref.read(notifyChannelProvider).live(next));
  }, fireImmediately: true);
});

/// What the phone offers; re-read with `ref.invalidate` when the app comes back.
final liveSystemStatusProvider = FutureProvider<LiveSystemStatus>(
  (ref) => ref.watch(notifyChannelProvider).liveStatus(),
);
