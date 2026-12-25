import 'package:esp32_photoframe_app/screens/settings/about_page.dart';
import 'package:esp32_photoframe_app/screens/settings/panel_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
  });

  Future<void> open(WidgetTester tester) async {
    final provider = await connectedProvider(frame);
    await provider.refreshAll();
    await pumpScreen(tester, provider, const AboutPage());
    await tester.pumpAndSettle();
  }

  testWidgets('a frame with a sensor tells how warm it is', (tester) async {
    await open(tester);
    expect(find.text('21.5 °C \u2022 40%'), findsOne);
    expect(find.text('Panel'), findsNothing); // a frame of one panel
  });

  testWidgets('one without a sensor does not', (tester) async {
    frame.sensor = {
      'temperature': null,
      'humidity': null,
      'status': 'read_error',
    };
    await open(tester);
    expect(find.text('Temperature and humidity'), findsNothing);
  });

  group('a driver board', () {
    setUp(() {
      frame.systemInfo.addAll({
        'panel': 'e6',
        'panels': [
          {'id': 'e6', 'label': '7.3" color', 'connector': '50-pin'},
          {'id': 'bw', 'label': '7.5" black and white', 'connector': '24-pin'},
        ],
      });
    });

    Future<void> choose(WidgetTester tester) async {
      await open(tester);
      expect(find.text('7.3" color'), findsOne);
      await tester.tap(find.text('Panel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('7.5" black and white'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Set the board's jumper"), findsOne);
      await tester.tap(find.text('Restart'));
      await tester.pump();
    }

    testWidgets('is told its panel, and is back once it restarted', (
      tester,
    ) async {
      await choose(tester);
      expect(find.text('The frame is restarting…'), findsOne);
      frame.unreachable = true;
      await tester.pump(PanelDialog.interval);
      await tester.pump(PanelDialog.interval);
      expect(find.byType(AlertDialog), findsOne);
      frame.unreachable = false;
      await tester.pump(PanelDialog.interval);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('7.5" black and white'), findsOne);
    });

    testWidgets('whose panel was changed elsewhere shows it', (tester) async {
      await open(tester);
      await tester.tap(find.text('Panel'));
      await tester.pumpAndSettle();
      frame.systemInfo['panel'] = 'bw';
      await tester.tap(find.text('7.5" black and white'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('7.5" black and white'), findsOne);
    });

    testWidgets('that stays away is given up on', (tester) async {
      await choose(tester);
      frame.unreachable = true;
      for (var i = 0; i < 40; i++) {
        await tester.pump(PanelDialog.interval);
      }
      expect(find.textContaining('has not come back yet'), findsOne);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    });
  });
}
