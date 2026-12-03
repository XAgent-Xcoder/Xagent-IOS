import 'package:xagent/remote/recovery_flags.dart';
import 'package:test/test.dart';

void main() {
  test('snapshotFirst defaults to true, relayPreferred defaults to false', () {
    expect(RecoveryFlags().snapshotFirst, isTrue);
    expect(RecoveryFlags().relayPreferred, isFalse);
  });

  test('flags can be toggled', () {
    final flags = RecoveryFlags();
    flags.snapshotFirst = true;
    flags.relayPreferred = true;
    expect(flags.snapshotFirst, isTrue);
    expect(flags.relayPreferred, isTrue);
  });

  test('current is a shared instance the app mutates', () {
    RecoveryFlags.current.snapshotFirst = true;
    expect(RecoveryFlags.current.snapshotFirst, isTrue);
    RecoveryFlags.current.snapshotFirst = false;
  });
}
