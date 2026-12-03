// The snapshot-cache write path serializes a live `SessionSnapshotEvent` to the
// follow wire frame and the read path decodes it with `parseFollowFrame`. This
// test proves the two halves agree: every event type a snapshot carries must
// round-trip through `toJson()` and come back byte-equal on the fields the
// transcript folds (seq, time, type, data).

import 'dart:convert' as dc;

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/json.dart' show asInt, asBool, asMap, asString, asList;
import 'package:test/test.dart';

void main() {
  final header = SessionHeader(
    id: 's1',
    version: 4,
    createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
    isSeeded: false,
    cwd: '/w',
    origin: 'claude',
  );
  final events = <SessionLogEvent>[
    SessionLogEvent.fromJson(
      {'seq': 1, 'time': 1750000000000, 'type': 'turn/start', 'data': {'turn': 1, 'reason': 'user'}},
    ),
    SessionLogEvent.fromJson(
      {'seq': 2, 'time': 1750000001000, 'type': 'step/start', 'data': {'turn': 1, 'step': 1}},
    ),
    SessionLogEvent.fromJson(
      {
        'seq': 3,
        'time': 1750000002000,
        'type': 'user/message',
        'data': {
          'id': 'm1',
          'role': 'user',
          'content': [{'type': 'text', 'text': 'hi'}],
          'source': {'kind': 'user', 'rpcId': 'r1'},
        },
      },
    ),
    SessionLogEvent.fromJson(
      {
        'seq': 4,
        'time': 1750000003000,
        'type': 'assistant/message',
        'data': {
          'turn': 1,
          'step': 1,
          'message': {
            'id': 'a1',
            'role': 'assistant',
            'content': [{'type': 'text', 'text': 'hello'}],
            'source': {'kind': 'model'},
          },
          'usage': {'inputTokens': 10, 'outputTokens': 5},
        },
      },
    ),
    SessionLogEvent.fromJson(
      {'seq': 5, 'time': 1750000004000, 'type': 'step/end', 'data': {'turn': 1, 'step': 1}},
    ),
    SessionLogEvent.fromJson({'seq': 6, 'time': 1750000005000, 'type': 'turn/end', 'data': {'turn': 1, 'reason': 'done'}}),
  ];
  final snapshot = SessionSnapshotEvent(
    sessionId: 's1',
    header: header,
    cursor: 6,
    events: events,
    hasMore: false,
    projections: const SessionProjections(-1, {'title': 'cache round trip'}),
    assistantRevision: null,
    activeAttempt: null,
  );

  test('a snapshot serializes to the follow frame and parses back unchanged', () {
    final frame = snapshot.toJson();
    expect(asInt(frame['cursor']), 6);
    expect(asBool(frame['hasMore']), false);
    final header = asMap(frame['header']);
    expect(asString(header?['id']), 's1');
    expect(asInt(header?['version']), 4);
    expect(asString(header?['origin']), 'claude');
    final records = asList(frame['records']);
    expect(records, isNotNull);
    expect(records!.length, 6);

    final decoded = parseFollowFrame('s1', frame);
    expect(decoded, isA<SessionSnapshotEvent>());
    final s = decoded as SessionSnapshotEvent;
    expect(s.cursor, 6);
    expect(s.hasMore, isFalse);
    expect(s.header.id, 's1');
    expect(s.header.version, 4);
    expect(s.header.createdAt, snapshot.header.createdAt);
    expect(s.header.isSeeded, snapshot.header.isSeeded);
    expect(s.header.cwd, snapshot.header.cwd);
    expect(s.header.origin, snapshot.header.origin);
    expect(s.header.parentSession, snapshot.header.parentSession);
    expect(s.header.agentPreset, snapshot.header.agentPreset);
    expect(s.projections.asOfSeq, snapshot.projections.asOfSeq);
    expect(s.projections.title, 'cache round trip');
    expect(s.assistantRevision, isNull);
    expect(s.activeAttempt, isNull);
    expect(s.events.length, 6);
    for (var i = 0; i < 6; i++) {
      final a = s.events[i];
      final b = snapshot.events[i];
      expect(a.seq, b.seq, reason: 'event $i seq');
      expect(a.time, b.time, reason: 'event $i time');
      expect(a.type, b.type, reason: 'event $i type');
      expect(a.data, b.data, reason: 'event $i data');
    }
  });

  test('toJson is stable across repeated calls', () {
    final one = snapshot.toJson();
    final two = snapshot.toJson();
    expect(encode(one), encode(two));
  });
}

String encode(Object? value) => dc.jsonEncode(value);
