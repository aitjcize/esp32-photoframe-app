import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:esp32_photoframe_app/screens/tailscale_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

class _Browser extends UrlLauncherPlatform with MockPlatformInterfaceMixin {
  final opened = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

void main() {
  late FakeFrame frame;
  late _Browser browser;

  setUp(() {
    resetStorage();
    UrlLauncherPlatform.instance = browser = _Browser();
    frame = FakeFrame()
      ..systemInfo['tailscale_supported'] = true
      ..tailscaleAfter = {
        'enable': {
          'state': 'login',
          'can_forget': true,
          'login_url': 'https://login.tailscale.com/a/123',
        },
        'disable': {'state': 'off', 'can_forget': true},
        'forget': {'state': 'off', 'can_forget': false},
      };
  });

  /// Pumps [seconds] of polling, which never settles.
  Future<void> wait(WidgetTester tester, [int seconds = 1]) async {
    for (var i = 0; i < seconds * 4; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await wait(tester);
  }

  Future<void> open(WidgetTester tester) async {
    await pumpScreen(
      tester,
      await connectedProvider(frame),
      const TailscaleScreen(),
    );
    await wait(tester);
  }

  List<String> changes() => [
    for (final r in frame.requestsTo('PUT', '/api/tailscale')) r.body,
  ];

  testWidgets('is in the settings of frames that can do it', (tester) async {
    Future<void> settings() async {
      await pumpScreen(
        tester,
        await connectedProvider(frame),
        const SettingsScreen(),
        size: const Size(420, 4000),
      );
      await tester.pumpAndSettle();
      await openSettingsPage(tester, 'Network');
    }

    await settings();
    await tester.tap(find.text('Tailscale'));
    await wait(tester);
    expect(find.byType(TailscaleScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    frame.systemInfo.remove('tailscale_supported');
    await settings();
    expect(find.text('Tailscale'), findsNothing);
  });

  testWidgets('turns on, and leads to the sign-in', (tester) async {
    await open(tester);
    expect(find.text('Off'), findsOneWidget);
    await tap(tester, 'Turn on');
    expect(changes(), isEmpty);
    await tap(tester, 'Restart now');
    expect(changes(), ['{"action":"enable"}']);
    expect(find.text('Restarting…'), findsOneWidget);
    await wait(tester, 6);
    await tap(tester, 'Sign in to Tailscale');
    expect(browser.opened, ['https://login.tailscale.com/a/123']);
    frame.tailscale = {
      'state': 'connected',
      'can_forget': true,
      'ip': '100.64.0.7',
    };
    await wait(tester, 4);
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('100.64.0.7'), findsOneWidget);
    expect(find.text('Sign in to Tailscale'), findsNothing);
  });

  testWidgets('turns off, and forgets', (tester) async {
    frame.tailscale = {'state': 'connected', 'can_forget': true};
    await open(tester);
    await tap(tester, 'Turn off');
    await tap(tester, 'Restart now');
    // Gone while it restarts, which is no error
    frame.unreachable = true;
    await wait(tester, 7);
    expect(find.text('Restarting…'), findsOneWidget);
    expect(find.textContaining('did not say'), findsNothing);
    frame.unreachable = false;
    await wait(tester, 6);
    expect(find.text('Off'), findsOneWidget);
    await tap(tester, 'Forget this tailnet');
    await tap(tester, 'Restart now');
    await wait(tester, 6);
    expect(changes().last, '{"action":"forget"}');
    expect(find.text('Forget this tailnet'), findsNothing);
  });

  testWidgets('a restart that takes the answer with it is not a failure', (
    tester,
  ) async {
    await open(tester);
    frame.lostReplies.add('PUT /api/tailscale');
    await tap(tester, 'Turn on');
    await tap(tester, 'Restart now');
    expect(find.text('Restarting…'), findsOneWidget);
  });

  testWidgets('a refusal is reported', (tester) async {
    await open(tester);
    frame.failures['PUT /api/tailscale'] = 409;
    await tap(tester, 'Turn on');
    await tap(tester, 'Restart now');
    expect(find.textContaining('Not changed'), findsOneWidget);
    await wait(tester, 2);
    expect(find.text('Turn on'), findsOneWidget);
  });

  testWidgets('a password the frame refuses is not sent over and over', (
    tester,
  ) async {
    frame.tailscale = {'state': 'connecting', 'can_forget': true};
    await open(tester);
    frame.password = 'new';
    await wait(tester, 4);
    expect(find.textContaining('wants its password'), findsOneWidget);
    final asked = frame.requestsTo('GET', '/api/tailscale').length;
    await wait(tester, 20);
    expect(frame.requestsTo('GET', '/api/tailscale'), hasLength(asked));
  });

  testWidgets('a password refused after the restart is said', (tester) async {
    await open(tester);
    await tap(tester, 'Turn on');
    await tap(tester, 'Restart now');
    frame.password = 'new';
    await wait(tester, 6);
    expect(find.text('Restarting…'), findsNothing);
    expect(find.textContaining('wants its password'), findsOneWidget);
  });

  testWidgets('a password refused for a change is not tried again', (
    tester,
  ) async {
    await open(tester);
    final asked = frame.requestsTo('GET', '/api/tailscale').length;
    frame.password = 'new';
    await tap(tester, 'Turn on');
    await tap(tester, 'Restart now');
    expect(find.textContaining('wants its password'), findsOneWidget);
    await wait(tester, 10);
    expect(frame.requestsTo('GET', '/api/tailscale'), hasLength(asked));
  });

  testWidgets('a hotspot frame has to join a WiFi first', (tester) async {
    frame.config['wifi_mode'] = 'hotspot';
    await open(tester);
    expect(find.textContaining('on your WiFi first'), findsOneWidget);
    await tester.tap(find.text('Turn on'));
    await wait(tester);
    expect(find.text('Restart now'), findsNothing);
  });

  testWidgets('opens no other address than the sign-in of Tailscale', (
    tester,
  ) async {
    frame.tailscale = {
      'state': 'login',
      'can_forget': true,
      'login_url': 'https://login.tailscale.com.example.com/a',
    };
    await open(tester);
    expect(find.text('Sign in to Tailscale'), findsNothing);
  });
}
