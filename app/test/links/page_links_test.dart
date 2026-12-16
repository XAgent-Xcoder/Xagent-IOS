// `xagent://open/<page>`: only pages from the fixed list open, pushed over the
// home route; anything else gets the router's toast and nothing else happens.

import 'package:xagent/links/app_links.dart';
import 'package:xagent/links/page_links.dart';
import 'package:xagent/state/sessions_state.dart';
import 'package:xagent/ui/features/feature_catalog.dart';
import 'package:xagent/ui/phone/phone_control_screen.dart';
import 'package:xagent/ui/settings/index/settings_pages.dart';
import 'package:xagent/ui/settings/index/spot_anchor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('pageLinkId', () {
    test('accepts exactly xagent://open/<known page>', () {
      expect(pageLinkId(Uri.parse('xagent://open/engine')), 'engine');
      expect(pageLinkId(Uri.parse('xagent://open/engine/')), 'engine');
      expect(pageLinkId(Uri.parse('XAGENT://OPEN/phone')), 'phone');
      expect(pageLinkId(Uri.parse('xagent://open/appearance')), 'appearance');
    });

    test('rejects other schemes, extra parts and unknown pages', () {
      for (final link in [
        'https://open/engine',
        'DSHGO://OPEN/phone',
        'xagent://open/forum',
        'xagent://open/community',
        'xagent://forum/auth?payload=test',
        'xagent://share/engine',
        'xagent://open',
        'xagent://open/',
        'xagent://open/engine/logs',
        'xagent://open/engine?x=1',
        'xagent://open/engine#top',
        'xagent://me@open/engine',
        'xagent://open:8080/engine',
        'xagent://open/Engine',
        'xagent://open/nope',
        // 全部功能 entries that are actions, web pages or need a conversation.
        'xagent://open/search',
        'xagent://open/share-profile',
        'xagent://open/cot-translation',
        'xagent://open/reference',
        'xagent://open/voice-input',
        'xagent://open/web',
        'xagent://open/files',
        'xagent://open/session-detail',
        'xagent://open/plugin-panel:pkg%23main',
      ]) {
        expect(pageLinkId(Uri.parse(link)), isNull, reason: link);
      }
    });
  });

  test('every link id resolves: settings through the index, the rest through 全部功能', () {
    final items = {
      for (final s in featureSections)
        for (final i in s.items) i.id: i,
    };
    for (final id in catalogPageLinks) {
      final item = items[id];
      expect(item, isNotNull, reason: '$id is not in 全部功能');
      expect(item!.native, isNotNull, reason: '$id is not a page');
      expect(item.action, isNull, reason: id);
      expect(item.needsSession, isFalse, reason: id);
    }
    expect(SettingsIndex.linkIds.intersection(catalogPageLinks), isEmpty);
    for (final id in pageLinkIds) {
      expect(pageForId(id, null, engineBlocked: false, phoneBlocked: false), isNotNull, reason: id);
    }
    expect(pageForId('search', null, engineBlocked: false, phoneBlocked: false), isNull);
  });

  test('store rejects retired pages even for old shortcuts', () {
    for (final id in ['forum', 'community']) {
      expect(pageLinkIds, isNot(contains(id)));
      expect(pageForId(id, null, engineBlocked: false, phoneBlocked: false), isNull);
      expect(SettingsIndex.rows.any((spot) => spot.id == id), isFalse);
    }
  });

  test('supported legacy page links still open', () {
    const before = {
      'schedules', 'permission', 'agent-presets', 'models', 'subagent-settings', 'agent-loop', //
      'shell-settings', 'web-search', 'plugins', 'plugin-inventory', 'cordis', 'agent-team', //
      'ds-bot', 'notifications', 'workspaces', 'general', 'account', 'remote', 'phone', //
      'engine', 'diagnostics', 'settings', 'appearance', 'pets', 'shared-links', 'engine-settings', //
      'all-features', 'background',
    };
    expect(pageLinkIds, containsAll(before));
  });

  test('a row link opens the page the row is on, at the row', () {
    for (final spot in SettingsIndex.rows.where((s) => s.link != null)) {
      final page = pageForId(spot.link!, null, engineBlocked: false, phoneBlocked: false);
      expect(page, isA<SpotFocus>(), reason: spot.link);
      page as SpotFocus;
      expect(page.target, spot.id);
      expect(page.child.runtimeType, settingsPage(spot.page, engineBlocked: false, phoneBlocked: false).runtimeType, reason: spot.link);
    }
    expect((pageForId('phone-confirm', null, engineBlocked: false, phoneBlocked: false)! as SpotFocus).child, isA<PhoneControlScreen>());
  });

  group('routing', () {
    late AppLinks links;
    late LinkRouter router;
    late List<(String, String?)> opened;

    setUp(() {
      links = AppLinks();
      router = LinkRouter(links.links, grace: Duration.zero);
      opened = [];
    });
    tearDown(() {
      router.dispose();
      links.dispose();
    });

    // The real LinkHost wiring, with light pages and a fixed open conversation.
    Future<void> pumpHome(WidgetTester tester, {String? session = 's1'}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            linkRouterProvider.overrideWithValue(router),
            currentSessionProvider.overrideWithBuild((ref, _) => session),
            pageLinkResolverProvider.overrideWithValue((id, sessionId) {
              opened.add((id, sessionId));
              return Scaffold(body: Text('page $id'));
            }),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  const LinkHost(),
                  Builder(
                    builder: (context) => TextButton(
                      onPressed: () => openReplyPageLink(context, 'xagent://open/phone'),
                      child: const Text('reply link'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('a known page opens over the home route with the open conversation', (tester) async {
      await pumpHome(tester);
      expect(await router.open(Uri.parse('xagent://open/engine')), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('page engine'), findsOneWidget);
      expect(opened, [('engine', 's1')]);
    });

    testWidgets('an unknown page shows one line and opens nothing', (tester) async {
      await pumpHome(tester);
      expect(await router.open(Uri.parse('xagent://open/nope')), isFalse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('无法打开这个链接'), findsOneWidget);
      expect(opened, isEmpty);
    });

    testWidgets('a link that arrives from outside opens the page too', (tester) async {
      await pumpHome(tester, session: null);
      links.add(Uri.parse('xagent://open/models'));
      await tester.pumpAndSettle();
      expect(find.text('page models'), findsOneWidget);
      expect(opened, [('models', null)]);
    });

    testWidgets('a reply link goes through the router; other links are left alone', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.text('reply link'));
      await tester.pumpAndSettle();
      expect(find.text('page phone'), findsOneWidget);

      final context = tester.element(find.byType(LinkHost, skipOffstage: false));
      expect(openReplyPageLink(context, 'https://example.com'), isFalse);
      expect(openReplyPageLink(context, 'xagent://share/abc'), isFalse);
      expect(openReplyPageLink(context, 'not a link'), isFalse);
      expect(opened, [('phone', 's1')]);
    });
  });
}
