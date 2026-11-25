// Dart 侧 LiveActivity 的 waitingKind 子态与 sinceMs 保留。
// lib/notify/live_activity.dart 的 liveActivityOf 产出，验证 toMap() 携带
// waitingKind 字段，以及 done/failed 不再置 null 的 sinceMs。

import 'package:xagent/notify/live_activity.dart';
import 'package:xagent/pets/pet_mood.dart';
import 'package:xagent/pets/pet_state.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _local = HostRef.local;
const _t0 = DateTime(2026, 11, 1, 9);

PetRun _run(String id, {String? root}) =>
    PetRun(_local, id, root: root, since: _t0);

PetState _pet(PetStateName state, {PetTarget? target}) =>
    PetState(state: state, target: target, packId: 'deepy');

PetPending _pending(bool question, {PetTarget? target}) => PetPending(
  key: 'evt-1',
  question: question,
  target: target,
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
