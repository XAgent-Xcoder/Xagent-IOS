// xagent://notify/open 处理器：点岛/锁屏卡片后打开对应会话。
// 仿 app/test/links/link_router_fallback_test.dart 的写法。

import 'dart:async';

import 'package:xagent/links/app_links.dart';
import 'package:xagent/links/notify_links.dart';
import 'package:xagent/state/hosts_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('notify/open host+sessionId → open called with decoded host and sessionId', (tester) async {
    final links = StreamController<Uri>();
    final router = LinkRouter(links.stream, grace: Duration.zero);
    addTearDown(() {
      router.dispose();
      unawaited(links.close());
    });
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final toasts = <String>[];
    router.attach(tester.element(find.byType(SizedBox)), toast: toasts.add);

    final opens = <(HostRef, String)>[];
    registerNotifyLinks(router, open: (host, sessionId) async {
      opens.add((host, sessionId));
    });
    await tester.pump();

    links.add(Uri.parse('xagent://notify/open?host=ssh%3Aabc&sessionId=s1'));
    await tester.pump();

    expect(opens, hasLength(1));
    expect(opens.first.$1, HostRef.ssh('abc'));
    expect(opens.first.$2, 's1');
    expect(toasts, isEmpty);
  });

  testWidgets('notify/open preserves relay targets and rejects damaged host values', (tester) async {
    final links = StreamController<Uri>();
    final router = LinkRouter(links.stream, grace: Duration.zero);
    addTearDown(() async {
      router.dispose();
      await links.close();
    });
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final toasts = <String>[];
    final opens = <(HostRef, String)>[];
    router.attach(tester.element(find.byType(SizedBox)), toast: toasts.add);
    registerNotifyLinks(router, open: (host, session) async {
      opens.add((host, session));
    });
    await tester.pump();
    const remote = HostRef.relay('test-1', name: 'Mac & iPad + 工作区');
    for (final host in [remote.encode(), 'relay:test-1', HostRef.local.encode(), 'ssh:', '{"kind":"relay"', 'unknown']) {
      links.add(Uri.parse('xagent://notify/open').replace(queryParameters: {'host': host, 'sessionId': 's+1'}));
      await tester.pump();
    }
    expect(opens, [(remote, 's+1'), (remote, 's+1'), (HostRef.local, 's+1')]);
    expect(opens.first.$1.name, remote.name);
    expect(toasts, hasLength(3));
  });

  testWidgets('notify/open missing sessionId → toast', (tester) async {
    final links = StreamController<Uri>();
    final router = LinkRouter(links.stream, grace: Duration.zero);
    addTearDown(() {
      router.dispose();
      unawaited(links.close());
    });
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final toasts = <String>[];
    router.attach(tester.element(find.byType(SizedBox)), toast: toasts.add);

    registerNotifyLinks(router, open: (host, sessionId) async {});
    await tester.pump();

    links.add(Uri.parse('xagent://notify/open?host=ssh%3Aabc'));
    await tester.pump();

    expect(toasts, ['无法打开这个链接']);
  });

  testWidgets('notify/open missing host → toast', (tester) async {
    final links = StreamController<Uri>();
    final router = LinkRouter(links.stream, grace: Duration.zero);
    addTearDown(() {
      router.dispose();
      unawaited(links.close());
    });
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final toasts = <String>[];
    router.attach(tester.element(find.byType(SizedBox)), toast: toasts.add);

    registerNotifyLinks(router, open: (host, sessionId) async {});
    await tester.pump();

    links.add(Uri.parse('xagent://notify/open?sessionId=s1'));
    await tester.pump();

    expect(toasts, ['无法打开这个链接']);
  });
}
