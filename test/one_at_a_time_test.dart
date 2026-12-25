import 'dart:async';

import 'package:esp32_photoframe_app/services/one_at_a_time.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('each waits for the one before, failed or not', () async {
    final inTurn = OneAtATime();
    final gate = Completer<void>();
    final ran = <int>[];
    final first = inTurn(() async {
      await gate.future;
      ran.add(1);
      throw StateError('no');
    });
    final second = inTurn(() async => ran.add(2));
    await pumpEventQueue();
    expect(ran, isEmpty);
    gate.complete();
    await expectLater(first, throwsStateError);
    await second;
    expect(ran, [1, 2]);
  });

  test('a choice made again stays until its own is saved', () {
    final choices = Choices();
    final first = choices.add({'on': true});
    final second = choices.add({'on': false, 'other': 1});
    final third = choices.add({'on': true});
    choices.done(first);
    expect(choices.values, {'on': true, 'other': 1});
    choices.done(second);
    expect(choices.values, {'on': true});
    choices.done(third);
    expect(choices.values, isEmpty);
  });
}
