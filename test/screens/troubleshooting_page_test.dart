import 'package:esp32_photoframe_app/screens/settings/troubleshooting_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;
  late List<String> copied;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
    frame.config['debug_log_enabled'] = false;
    copied = [];
  });

  Future<void> open(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        copied.add(call.arguments['text']);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final provider = await connectedProvider(frame);
    await provider.refreshAll();
    await pumpScreen(tester, provider, const TroubleshootingPage());
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('a log is kept, read, copied and deleted', (tester) async {
    frame.debugLog = 'I (1) main: start\nW (2) wifi: caf\u00e9 is weak\n';
    await open(tester);
    expect(find.text('Last crash'), findsNothing);
    await tap(tester, find.text('Keep a log'));
    expect(frame.patches.last, {'debug_log_enabled': true});

    await tap(tester, find.text('Show the log'));
    expect(find.text('W (2) wifi: caf\u00e9 is weak'), findsOne);
    await tap(tester, find.byTooltip('Copy the log'));
    expect(copied, ['I (1) main: start\nW (2) wifi: caf\u00e9 is weak']);
    await tap(tester, find.byTooltip('Delete the log'));
    await tap(tester, find.text('Delete'));
    expect(frame.debugLog, isNull);
    expect(find.text('Nothing is logged yet'), findsOne);
  });

  testWidgets('of a long log the end is copied', (tester) async {
    frame.debugLog = [
      for (var i = 0; i < 5000; i++) '$i'.padLeft(99, '.'),
    ].join('\n');
    await open(tester);
    await tap(tester, find.text('Show the log'));
    await tap(tester, find.byTooltip('Copy the log'));
    expect(find.text('The last 2000 lines are copied'), findsOne);
    expect(copied.single, endsWith('4999'));
    expect(copied.single.length, lessThanOrEqualTo(DebugLogPage.copied));
  });

  testWidgets('a log that cannot be read says why', (tester) async {
    frame.failures['GET /api/debug/log'] = 500;
    await open(tester);
    await tap(tester, find.text('Show the log'));
    expect(find.textContaining('Could not read the log'), findsOne);
  });

  testWidgets('a frame without storage keeps none', (tester) async {
    frame.systemInfo['sdcard_inserted'] = false;
    await open(tester);
    expect(find.textContaining('needs storage'), findsOne);
    expect(find.text('Show the log'), findsNothing);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
  });

  testWidgets('a crash is told, copied and deleted', (tester) async {
    frame.systemInfo['last_crash'] = {
      'summary': 'CRASH v2.21.0 task=main pc=0x42',
      'reason': 'LoadProhibited',
      'firmware': 'v2.21.0',
      'time': 1796957956,
    };
    await open(tester);
    expect(find.textContaining('The frame crashed on'), findsOne);
    expect(find.text('LoadProhibited \u2022 v2.21.0'), findsOne);
    await tap(tester, find.text('Copy the report'));
    expect(copied, ['CRASH v2.21.0 task=main pc=0x42']);
    await tap(tester, find.text('Delete the report'));
    expect(find.text('Last crash'), findsNothing);
  });
}
