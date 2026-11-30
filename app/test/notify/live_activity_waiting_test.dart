// Dart 侧 LiveActivity 的 waitingKind 子态与 sinceMs 保留。
// lib/notify/live_activity.dart 的 liveActivityOf 产出，验证 toMap() 携带
// waitingKind 字段，以及 done/failed 不再置 null 的 sinceMs。

import 'package:xagent/notify/live_activity.dart';
import 'package:xagent/pets/pet_mood.dart';
import 'package:xagent/pets/pet_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _local = HostRef.local;
final _t0 = DateTime(2026, 11, 1, 9);

PetRun _run(String id, {String? root}) =>
    PetRun(_local, id, root: root, since: _t0);

PetState _pet(PetStateName state, {PetTarget? target, bool foreground = false}) =>
    PetState(state: state, target: target, foreground: foreground, packId: 'deepy');

PetPending _pending(bool question, {PetTarget? target}) => PetPending(
  host: target?.host ?? _local,
  sessionId: target?.sessionId ?? 'a',
  key: 'evt-1',
  question: question,
);

void main() {
  const a = PetTarget(_local, 'a');

  test('waiting + approval → waitingKind == approval, sinceMs non-null', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.notification, target: a),
      runs: [_run('s1', root: 'a')],
      pending: [_pending(false, target: a)],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.waiting);
    expect(activity.toMap()['waitingKind'], 'approval');
    expect(activity.toMap()['sinceMs'], isNotNull);
  });

  test('waiting + question → waitingKind == question, sinceMs non-null', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.notification, target: a),
      runs: [_run('s1', root: 'a')],
      pending: [_pending(true, target: a)],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.waiting);
    expect(activity.toMap()['waitingKind'], 'question');
    expect(activity.toMap()['sinceMs'], isNotNull);
  });

  test('done → sinceMs non-null (改动②)', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.attention, target: a),
      runs: [_run('s1', root: 'a')],
      pending: [],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.done);
    expect(activity.toMap()['sinceMs'], isNotNull);
  });

  // 回归①：覆盖实际生成终态的路径。A 轮已从 runs 移出（done 推送在 run 被
  // 剪掉之后才到），started 不再能直接从 runs 里找到它——靠记住的开始时间
  // （sinces）兜底，sinceMs 仍保留，Swift 才能重建出与卡匹配的 runRef。
  test('done after run pruned → sinceMs from remembered sinces, not null', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.attention, target: a),
      runs: [],                       // A 轮已移出 runs
      pending: [],
      sinces: {a: _t0},               // 跑过时的开始时间被记住
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.done);
    // 必须是主对话的 _t0，不是子代理 8 点的时间
    expect(activity.toMap()['sinceMs'], _t0.millisecondsSinceEpoch); // 不再是 null/0
  });

  test('failed → sinceMs non-null (改动②)', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.error, target: a),
      runs: [_run('s1', root: 'a')],
      pending: [],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.failed);
    expect(activity.toMap()['sinceMs'], isNotNull);
  });

  // 回归①（失败版）：A 轮失败、移出 runs，靠记住的开始时间兜底。
  test('failed after run pruned → sinceMs from remembered sinces', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.error, target: a),
      runs: [],
      pending: [],
      sinces: {a: _t0},
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.failed);
    expect(activity.toMap()['sinceMs'], _t0.millisecondsSinceEpoch);
  });

  // 无法确认归属（既不在 runs 也没记住的开始时间）时，sinceMs 缺失。
  // Swift 按 0 重建 runRef，与当前活动对不上 → 判为旧轮迟到丢弃，原卡不动。
  // 这是「确实无法确认归属」的预期行为：不误结束新轮。
  test('done with no identity → sinceMs absent (unattributable terminal)', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.attention, target: a),
      runs: [],
      pending: [],
      sinces: {},
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.done);
    expect(activity.toMap()['sinceMs'], isNull);
  });

  // 回归②：子代理跑在主对话之前（since 更早），且主对话结束、移出 runs。
  // 若 started() 把子代理的开始时间当作该轮的标识，runRef 会用子代理的 sinceMs
  // 重建，与卡不匹配 → Swift 判为旧轮迟到丢弃 done。必须只用主对话的开始时间。
  test('done with a subagent still running → sinceMs is the top-level start, not the subagent start', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.attention, target: a),
      runs: [
        PetRun(_local, 'sub', root: 'a', subagent: true, since: DateTime(2026, 11, 1, 8)), // 子代理，更早
      ],
      pending: [],
      sinces: {a: _t0}, // 主对话（已在 runs 里被剪掉）记住的开始时间
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.done);
    // 必须是主对话的 _t0，不是子代理 8 点的时间
    expect(activity.toMap()['sinceMs'], _t0.millisecondsSinceEpoch);
  });

  // 回归②：主对话仍在 runs 里、但子代理也在跑且 since 更早，started() 不得
  // 被子代理的更早开始时间抢走该轮身份。
  test('running with subagent earlier → sinceMs is the top-level start', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.working, target: a),
      runs: [
        _run('s1', root: 'a'), // 主对话 _t0
        PetRun(_local, 'sub', root: 'a', subagent: true, since: DateTime(2026, 11, 1, 8)),
      ],
      pending: [],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.running);
    expect(activity.toMap()['sinceMs'], _t0.millisecondsSinceEpoch);
  });

  test('running → waitingKind absent, sinceMs non-null', () {
    final activity = liveActivityOf(
      pet: _pet(PetStateName.thinking, target: a),
      runs: [_run('s1', root: 'a')],
      pending: [],
    );
    expect(activity, isNotNull);
    expect(activity!.kind, LiveKind.running);
    expect(activity.toMap().containsKey('waitingKind'), isFalse);
    expect(activity.toMap()['sinceMs'], isNotNull);
  });
}
