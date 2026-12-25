import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;
  late DeviceProvider provider;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
  });

  Future<void> open(WidgetTester tester) async {
    provider = await connectedProvider(frame);
    await provider.refreshAll();
    await pumpScreen(tester, provider, const SettingsScreen());
    await tester.pumpAndSettle();
  }

  FilledButton erase(WidgetTester tester) =>
      tester.widget(find.widgetWithText(FilledButton, 'Erase'));

  testWidgets('says how full it is, and erases it once that is certain', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('3 MB free'), findsOne);
    await openSettingsPage(tester, 'Storage');
    expect(find.text('SD card'), findsOne);
    expect(find.text('1 MB of 4 MB used'), findsOne);

    await tester.tap(find.text('Erase all pictures'));
    await tester.pumpAndSettle();
    expect(erase(tester).onPressed, isNull);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Erase'));
    await tester.pumpAndSettle();
    expect(frame.requestsTo('POST', '/api/format-storage'), hasLength(1));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('0 bytes of 4 MB used'), findsOne);
    expect(provider.albums.map((a) => a.name), ['Default']);
  });

  testWidgets('a format that fails is told, and what was there is still', (
    tester,
  ) async {
    await open(tester);
    await openSettingsPage(tester, 'Storage');
    frame.refusals['POST /api/format-storage'] = 'Failed to format storage';
    await tester.tap(find.text('Erase all pictures'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Erase'));
    await tester.pumpAndSettle();
    expect(find.text('Not erased: Failed to format storage'), findsOne);
    expect(erase(tester).onPressed, isNotNull);
    expect(provider.albums, hasLength(2));
  });

  testWidgets('a frame without its card asks for one', (tester) async {
    frame.systemInfo.addAll({
      'sdcard_inserted': false,
      'storage_total': 0,
      'storage_used': 0,
    });
    await open(tester);
    await openSettingsPage(tester, 'Storage');
    expect(find.text('No SD card'), findsOne);
    expect(find.textContaining('put a card in'), findsOne);
    expect(find.text('Erase all pictures'), findsNothing);
  });

  testWidgets('a frame that has none says so', (tester) async {
    frame.systemInfo.addAll({
      'has_sdcard': false,
      'sdcard_inserted': false,
      'storage_total': 0,
      'storage_used': 0,
    });
    await open(tester);
    await openSettingsPage(tester, 'Storage');
    expect(find.text('No storage'), findsOne);
    expect(find.text('Erase all pictures'), findsNothing);
  });
}
