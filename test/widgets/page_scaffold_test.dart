import 'dart:io';

import 'package:esp32_photoframe_app/widgets/page_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('leaves room for what the phone shows at its sides', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(466, 678)
      ..devicePixelRatio = 1
      // An iPhone Duo's strip with the time
      ..padding = const FakeViewPadding(right: 72, bottom: 34);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: PageScaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: const [SizedBox(key: Key('row'), height: 50)],
          ),
        ),
      ),
    );
    final row = tester.getRect(find.byKey(const Key('row')));
    expect((row.left, row.right), (16, 466 - 72 - 16));
    // The page still scrolls behind the home indicator
    expect(tester.getRect(find.byType(ListView)).bottom, 678);
  });

  test('every page is built with it', () {
    final bare = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            !file.path.endsWith('page_scaffold.dart') &&
            RegExp(r'(?<!\w)Scaffold\(').hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(bare, isEmpty);
  });
}
