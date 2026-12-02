import 'package:esp32_photoframe_app/screens/rotation_schedule_screen.dart';
import 'package:esp32_photoframe_app/services/cron.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late List<List<String>?> results;

  setUp(() {
    resetStorage();
    results = [];
  });

  /// Opens the editor on [initial] and returns once it is shown. Saving or
  /// backing out lands the result in [results].
  Future<void> open(
    WidgetTester tester,
    List<String> initial, {
    bool supportsCron = true,
    QuietHours? sleep,
  }) async {
    // The 140px dropdowns fit "minutes" in the platform font, not in the
    // test font's square glyphs.
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPushed<List<String>>(
      tester,
      providerFor(FakeFrame()),
      RotationScheduleScreen(
        initial: initial,
        supportsCron: supportsCron,
        sleep: sleep,
      ),
      results,
    );
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
  }

  bool saveEnabled(WidgetTester tester) =>
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Save'))
          .onPressed !=
      null;

  Future<void> pick(WidgetTester tester, String label, String item) async {
    await tester.tap(find.widgetWithText(DropdownButtonFormField<int>, label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(item).last);
    await tester.pumpAndSettle();
  }

  testWidgets('saving unchanged returns the schedule as it was', (
    tester,
  ) async {
    await open(tester, ['0 */12 *']);
    expect(find.text('Schedule 1'), findsOneWidget);
    expect(find.text('Rotate every 12 hours, every day'), findsOneWidget);
    expect(find.text('Upcoming rotations'), findsOneWidget);
    expect(find.byType(Chip), findsNWidgets(4));
    await save(tester);
    expect(results, [
      ['0 */12 *'],
    ]);
  });

  testWidgets('backing out returns nothing', (tester) async {
    await open(tester, ['0 */12 *']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(results, [null]);
  });

  testWidgets('weekdays limit the days of the rule', (tester) async {
    await open(tester, ['0 */12 *']);
    await tester.tap(find.text('Weekdays'));
    await tester.pumpAndSettle();
    expect(find.text('Rotate every 12 hours, weekdays'), findsOneWidget);
    await save(tester);
    expect(results.single, ['0 */12 1-5']);
  });

  testWidgets('custom days keep at least one day', (tester) async {
    await open(tester, ['0 9 1']);
    expect(find.text('Rotate at 9:00 AM, Mon'), findsOneWidget);
    // Mon is the only day: deselecting it is ignored.
    await tester.tap(find.widgetWithText(FilterChip, 'Mon'));
    await tester.pumpAndSettle();
    expect(find.text('Rotate at 9:00 AM, Mon'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, 'Fri'));
    await tester.pumpAndSettle();
    expect(find.text('Rotate at 9:00 AM, Mon, Fri'), findsOneWidget);
    await save(tester);
    expect(cardFromCron(results.single!.single).customDays, {1, 5});
  });

  testWidgets('an interval window is bounded by From and To', (tester) async {
    await open(tester, ['0 * *']);
    await pick(tester, 'From', '08:00');
    await pick(tester, 'To', '18:00');
    expect(
      find.text('Rotate every hour, 8 AM–6 PM, every day'),
      findsOneWidget,
    );
    await pick(tester, 'Every', '3');
    await save(tester);
    expect(results.single, ['0 8-18/3 *']);
  });

  testWidgets('moving From past To drags To along', (tester) async {
    await open(tester, ['0 8-10 *']);
    await pick(tester, 'From', '11:00');
    expect(find.textContaining('11 AM–11 AM'), findsOneWidget);
  });

  testWidgets('minutes are offered in their own steps', (tester) async {
    await open(tester, ['0 */12 *']);
    await tester.tap(
      find.widgetWithText(DropdownButtonFormField<String>, 'Unit'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('minutes').last);
    await tester.pumpAndSettle();
    await pick(tester, 'Every', '30');
    await save(tester);
    expect(cronToInterval(results.single!), 30 * 60);
  });

  testWidgets('specific times compile to one rule per minute value', (
    tester,
  ) async {
    await open(tester, ['0 */12 *']);
    await tester.tap(find.text('At specific times'));
    await tester.pumpAndSettle();
    expect(find.text('08:00'), findsOneWidget);
    await tester.tap(find.text('Add time'));
    await tester.pumpAndSettle();
    expect(find.text('12:00'), findsOneWidget);
    await save(tester);
    expect(results.single, ['0 8,12 *']);
  });

  testWidgets('removing the last time puts noon back', (tester) async {
    await open(tester, ['0 8 *']);
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('12:00'), findsOneWidget);
    await save(tester);
    expect(results.single, ['0 12 *']);
  });

  testWidgets('a time can be edited with the picker', (tester) async {
    await open(tester, ['30 7 *']);
    await tester.tap(find.text('07:30'));
    await tester.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('07:30'), findsOneWidget);
  });

  testWidgets('schedules can be added and removed', (tester) async {
    await open(tester, ['0 8 *']);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    await tester.tap(find.text('Add another schedule'));
    await tester.pumpAndSettle();
    expect(find.text('Schedule 2'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNWidgets(2));
    await save(tester);
    expect(results.single, ['0 8 *', '0 */12 *']);
  });

  testWidgets('a removed schedule is not saved', (tester) async {
    await open(tester, ['0 8 *', '0 20 *']);
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    expect(find.text('Schedule 2'), findsNothing);
    await save(tester);
    expect(results.single, ['0 20 *']);
  });

  testWidgets('more than seven rules cannot be saved', (tester) async {
    await open(tester, [for (var h = 0; h < 8; h++) '$h $h *']);
    await tester.scrollUntilVisible(find.textContaining('This uses 8'), 300);
    expect(saveEnabled(tester), isFalse);
    final add = tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text('Add another schedule'),
        matching: find.byWidgetPredicate((w) => w is OutlinedButton),
      ),
    );
    expect(add.onPressed, isNull);
  });

  group('advanced cron', () {
    testWidgets('edits the rule as text and validates it', (tester) async {
      await open(tester, ['0 */12 *']);
      await tester.tap(find.text('Advanced (cron)'));
      await tester.pumpAndSettle();
      expect(find.text('0 */12 *'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField), '61 * *');
      await tester.pumpAndSettle();
      expect(find.text('Invalid cron expression'), findsOneWidget);
      expect(saveEnabled(tester), isFalse);

      await tester.enterText(find.byType(TextFormField), '15 9 1-5');
      await tester.pumpAndSettle();
      expect(find.text('Custom: 15 9 1-5'), findsOneWidget);
      await save(tester);
      expect(results.single, ['15 9 1-5']);
    });

    testWidgets('back to the builder reads the edited rule', (tester) async {
      await open(tester, ['0 */12 *']);
      await tester.tap(find.text('Advanced (cron)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '45 6 *');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use builder'));
      await tester.pumpAndSettle();
      expect(find.text('06:45'), findsOneWidget);
      expect(find.text('Rotate at 6:45 AM, every day'), findsOneWidget);
    });

    testWidgets('a times card with several minutes splits into rules', (
      tester,
    ) async {
      await open(tester, ['30 9 *']);
      await tester.tap(find.text('Add time'));
      await tester.pumpAndSettle();
      expect(find.text('Rotate at 9:30 AM, 12:00 PM, every day'), findsOne);
      await tester.tap(find.text('Advanced (cron)'));
      await tester.pumpAndSettle();
      // 09:30 and 12:00 need a rule each: the second gets its own card.
      expect(find.text('Schedule 2'), findsOneWidget);
      await save(tester);
      expect(results.single, ['30 9 *', '0 12 *']);
    });
  });

  group('pre-cron firmware', () {
    testWidgets('offers a single interval with a banner', (tester) async {
      await open(tester, ['0 */2 *'], supportsCron: false);
      expect(find.textContaining('only supports a simple repeating'), findsOne);
      expect(find.text('Add another schedule'), findsNothing);
      expect(find.text('Advanced (cron)'), findsNothing);
      expect(find.text('Weekdays'), findsNothing);
      await pick(tester, 'Every', '4');
      await save(tester);
      expect(cronToInterval(results.single!), 4 * 3600);
    });

    testWidgets('an unusual interval is kept as an option', (tester) async {
      // 12 minutes is not one of the preset steps.
      await open(tester, [intervalToCron(12 * 60)], supportsCron: false);
      expect(find.text('12'), findsOneWidget);
      await save(tester);
      expect(cronToInterval(results.single!), 12 * 60);
    });

    testWidgets('a schedule that is not an interval starts at hourly', (
      tester,
    ) async {
      await open(tester, ['0 8 1-5'], supportsCron: false);
      await save(tester);
      expect(cronToInterval(results.single!), 3600);
    });
  });

  testWidgets('quiet hours covering the whole day leave nothing upcoming', (
    tester,
  ) async {
    await open(tester, [
      '0 3 *',
    ], sleep: const QuietHours(true, 0, 23 * 60 + 59));
    expect(find.text('No upcoming rotations for this schedule.'), findsOne);
  });
}
