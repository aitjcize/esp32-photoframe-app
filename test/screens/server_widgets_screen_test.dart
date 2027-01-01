import 'package:esp32_photoframe_app/models/added_widget.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/pages_screen.dart';
import 'package:esp32_photoframe_app/screens/server_widgets_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/fake_browser.dart';
import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// The widgets that people add to the server.
void main() {
  late FakeServer server;

  Map<String, Object?> trains(String version) => {
    'id': 'someone/trains',
    'name': 'Trains',
    'description': 'When the next ones leave',
    'icon': 'train',
    'version': version,
  };

  Map<String, Object?> from(String commit) => {
    'from': 'github',
    'repo': 'someone/widgets',
    'ref': 'main',
    'folder': 'trains',
    'commit': commit,
  };

  Map<String, Object?> installed({List<String> pages = const []}) => {
    ...trains('1.0.0'),
    'origin': from('aaa'),
    'reads': ['The time'],
    'pages': pages,
  };

  setUp(() {
    resetStorage();
    server = FakeServer()
      ..pages = []
      ..onGitHub = {
        'widget': trains('1.1.0'),
        'origin': from('bbb'),
        'reads': ['The time', 'Entities of Home Assistant you pick'],
      };
  });

  Future<void> open(WidgetTester tester, [Widget? screen]) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      screen ?? const ServerWidgetsScreen(),
      server: signedIn,
      size: const Size(420, 1200),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.last);
    await tester.pumpAndSettle();
    await tester.tap(finder.last);
    await tester.pumpAndSettle();
  }

  Future<void> look(WidgetTester tester, String address) async {
    await tap(tester, find.text('Add from GitHub'));
    await tester.enterText(find.byType(TextField), address);
    await tap(tester, find.text('Look'));
  }

  Object? sent(String call) => server.bodies[server.calls.lastIndexOf(call)];

  testWidgets('open from the Pages tab, which is read anew after', (
    tester,
  ) async {
    await open(tester, const PagesScreen(active: true));
    final before = server.calls.where((c) => c == 'GET /api/widgets').length;
    await tap(tester, find.text('Widgets'));
    expect(find.byType(ServerWidgetsScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      server.calls.where((c) => c == 'GET /api/widgets').length,
      before + 1,
    );
  });

  testWidgets('are installed as they were looked at', (tester) async {
    await open(tester);
    await look(tester, ' https://github.com/someone/widgets/tree/main/trains ');
    expect(find.text('Trains 1.1.0'), findsOneWidget);
    expect(find.textContaining('From GitHub, not reviewed'), findsOneWidget);
    expect(find.text('• The time'), findsOneWidget);
    // Its code has not run yet
    expect((sent('POST /api/widgets/look')! as Map)['draw'], isNull);
    expect(server.calls, isNot(contains('POST /api/widgets/install')));

    await tap(tester, find.text('Install'));
    expect(sent('POST /api/widgets/install'), {
      'url': 'https://github.com/someone/widgets/tree/main/trains',
      'commit': 'bbb',
      'replace': false,
    });
    expect(find.text('Trains 1.1.0 is installed'), findsOneWidget);
    expect(find.textContaining('Not on a page yet'), findsOneWidget);
  });

  testWidgets('show what they look like before they are installed', (
    tester,
  ) async {
    await open(tester);
    await look(tester, 'someone/widgets');
    await tap(tester, find.text('Show what it looks like'));
    final asked = sent('POST /api/widgets/look')! as Map;
    expect((asked['draw'], asked['commit']), (true, 'bbb'));
    expect(find.text('On cards'), findsOneWidget);
    expect(find.text('In a strip'), findsOneWidget);
    expect(find.text('Its text is cut off'), findsOneWidget);
    expect(find.text('Install'), findsOneWidget);
  });

  testWidgets('say why one can’t be added', (tester) async {
    server.onGitHub = null;
    await open(tester);
    await look(tester, 'someone/nothing');
    expect(find.text('no widget.yaml'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
  });

  testWidgets('stay to be tried again when installing fails', (tester) async {
    server.failingOnce.add('POST /api/widgets/install');
    await open(tester);
    await look(tester, 'someone/widgets');
    await tap(tester, find.text('Install'));
    expect(find.text('it broke'), findsOneWidget);
    await tap(tester, find.text('Install'));
    expect(find.text('Trains 1.1.0 is installed'), findsOneWidget);
  });

  testWidgets('are updated to a newer one, with what is new', (tester) async {
    server
      ..added = [installed()]
      ..newerCommit = 'bbb'
      ..onGitHub = {...server.onGitHub!, 'installed': installed()};
    await open(tester);
    await tap(tester, find.byTooltip('More for Trains'));
    await tap(tester, find.text('Look for an update'));
    final asked = sent('POST /api/widgets/look')! as Map;
    expect(asked['url'], 'https://github.com/someone/widgets/tree/main/trains');
    expect(asked['commit'], 'bbb');
    expect(find.text('• The time'), findsOneWidget);
    expect(
      find.text('• Entities of Home Assistant you pick (new in this version)'),
      findsOneWidget,
    );
    await tap(tester, find.text('Replace version 1.0.0'));
    expect((sent('POST /api/widgets/install')! as Map)['replace'], true);
    expect(find.text('Trains 1.1.0'), findsOneWidget);
  });

  testWidgets('say when there is none newer', (tester) async {
    server.added = [installed()];
    await open(tester);
    await tap(tester, find.byTooltip('More for Trains'));
    await tap(tester, find.text('Look for an update'));
    expect(find.text('Trains is up to date'), findsOneWidget);
    expect(server.calls, isNot(contains('POST /api/widgets/look')));
  });

  testWidgets('can replace a broken one', (tester) async {
    server.onGitHub = {...server.onGitHub!, 'broken': true};
    await open(tester);
    await look(tester, 'someone/widgets');
    await tap(tester, find.text('Replace the broken one'));
    expect((sent('POST /api/widgets/install')! as Map)['replace'], true);
  });

  testWidgets('are removed once that is confirmed', (tester) async {
    server.added = [installed()];
    await open(tester);
    await tap(tester, find.byTooltip('More for Trains'));
    await tap(tester, find.text('Remove'));
    await tap(tester, find.text('Cancel'));
    expect(server.added, hasLength(1));

    await tap(tester, find.byTooltip('More for Trains'));
    await tap(tester, find.text('Remove'));
    await tap(tester, find.widgetWithText(FilledButton, 'Remove'));
    expect(server.calls, contains('DELETE /api/widgets/someone/trains'));
    expect(find.text('Trains 1.0.0'), findsNothing);
  });

  testWidgets('stay while a page has them', (tester) async {
    server
      ..added = [
        installed(pages: ['Morning']),
      ]
      ..inUse = 'It is on the page Morning';
    await open(tester);
    expect(find.textContaining('On Morning'), findsOneWidget);
    await tap(tester, find.byTooltip('More for Trains'));
    await tap(tester, find.text('Remove'));
    await tap(tester, find.widgetWithText(FilledButton, 'Remove'));
    expect(find.text('It is on the page Morning'), findsOneWidget);
    expect(find.text('Trains 1.0.0'), findsOneWidget);
  });

  testWidgets('that can’t be used are listed with the reason', (tester) async {
    server.added = [
      {'id': 'local/tides', 'error': 'widget.yaml: no name'},
    ];
    await open(tester);
    expect(find.text('widget.yaml: no name'), findsOneWidget);
    await tap(tester, find.byTooltip('Remove local/tides'));
    await tap(tester, find.widgetWithText(FilledButton, 'Remove'));
    expect(server.added, isEmpty);
  });

  testWidgets('show their code at the commit on the server', (tester) async {
    final browser = FakeBrowser();
    final real = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = browser;
    addTearDown(() => UrlLauncherPlatform.instance = real);
    server.added = [installed()];
    await open(tester);
    await tap(tester, find.text('Trains 1.0.0'));
    expect(find.text('Install'), findsNothing);
    await tap(tester, find.text('Show what it looks like'));
    expect(server.calls, contains('GET /api/widgets/someone/trains/pictures'));
    await tap(tester, find.text('See its code'));
    expect(browser.opened, [
      'https://github.com/someone/widgets/tree/aaa/trains',
    ]);
  });

  test('a branch or folder with odd signs keeps its address', () {
    const origin = WidgetOrigin(
      from: 'github',
      repo: 'a/b',
      ref: 'fix/50%',
      folder: 'my widgets/x#1',
      commit: 'c',
    );
    expect(
      '${origin.address}',
      'https://github.com/a/b/tree/fix/50%25/my%20widgets/x%231',
    );
  });
}
