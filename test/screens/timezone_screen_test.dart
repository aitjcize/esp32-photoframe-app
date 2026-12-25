import 'package:esp32_photoframe_app/screens/settings/timezone_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late List<String?> picked;

  Future<void> open(
    WidgetTester tester, {
    String current = 'UTC0',
    String? phone,
  }) async {
    resetStorage();
    const channel = MethodChannel('espframe/timezone');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => phone);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    picked = [];
    await pumpPushed<String>(
      tester,
      providerFor(FakeFrame()),
      TimezoneScreen(current: current),
      picked,
    );
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  testWidgets('a city is found by part of its name', (tester) async {
    await open(tester);
    expect(find.text('The frame uses UTC'), findsOne);
    await search(tester, 'new yo');
    expect(find.byType(ListTile), findsOne);
    expect(find.text('America • UTC−5, with daylight saving'), findsOne);
    await tester.tap(find.text('New York'));
    await tester.pumpAndSettle();
    expect(picked, ['EST5EDT,M3.2.0,M11.1.0']);
  });

  testWidgets('also by the newer name of a zone', (tester) async {
    await open(tester);
    await search(tester, 'Kyiv');
    await tester.tap(find.text('Kyiv').last);
    await tester.pumpAndSettle();
    expect(picked.single, startsWith('EET-2EEST'));
  });

  testWidgets("the phone's zone is one tap, unless the frame has it", (
    tester,
  ) async {
    await open(tester, phone: 'Asia/Taipei');
    await tester.tap(find.text("Use this phone's time zone"));
    await tester.pumpAndSettle();
    expect(picked, ['CST-8']);

    await open(tester, phone: 'Asia/Taipei', current: 'CST-8');
    expect(find.text("Use this phone's time zone"), findsNothing);
  });

  testWidgets('a rule no city goes by is shown and kept, or typed', (
    tester,
  ) async {
    await open(tester, current: 'XYZ-3:07');
    expect(find.text('The frame uses UTC+3:07'), findsOne);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(picked, [null]);

    await open(tester, current: 'nonsense');
    expect(find.text('The frame uses nonsense'), findsOne);
    await search(tester, 'Atlantis');
    expect(find.textContaining('No such city'), findsOne);
    await search(tester, 'ABC-3:30');
    await tester.tap(find.text('Use "ABC-3:30"'));
    await tester.pumpAndSettle();
    expect(picked, ['ABC-3:30']);
  });
}
