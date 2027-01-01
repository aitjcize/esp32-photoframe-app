import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/settings/calibration_page.dart';
import 'package:esp32_photoframe_app/screens/settings/picture_page.dart';
import 'package:esp32_photoframe_app/services/epaper/calibration.dart';
import 'package:esp32_photoframe_app/services/stored_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// What a panel was measured to look like, from the frame's settings.
void main() {
  setUp(resetStorage);

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, DeviceProvider provider) async {
    await pumpScreen(tester, provider, const PicturePage());
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Calibration'));
  }

  Finder field(String key) => find.byKey(ValueKey(key));
  String shown(WidgetTester tester, String key) =>
      tester.widget<TextField>(field(key)).controller!.text;
  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.enterText(field(key), text);
    await tester.pumpAndSettle();
  }

  final save = find.widgetWithText(FilledButton, 'Save');
  bool canSave(WidgetTester tester) =>
      tester.widget<FilledButton>(save).enabled;

  testWidgets('a color is changed, and all of them are sent', (tester) async {
    final frame = FakeFrame()
      ..paletteSettings = calibrationJson({
        ...usualCalibration('spectra6'),
        'red.r': 140,
      }, 'spectra6');
    final provider = await connectedProvider(frame);
    await open(tester, provider);
    expect(shown(tester, 'red.r'), '140');
    expect(canSave(tester), isFalse);
    await type(tester, 'red.r', '300');
    expect(find.text('0 to 255'), findsOneWidget);
    expect(canSave(tester), isFalse);
    await type(tester, 'red.r', '150');
    await tap(tester, save);
    expect(frame.paletteSettings['red'], {'r': 150, 'g': 19, 'b': 0});
    expect(frame.paletteSettings['green'], {'r': 39, 'g': 102, 'b': 60});
    expect(frame.paletteSettings, hasLength(6));
    expect(canSave(tester), isFalse);
    // Previews are made by it from now on
    expect(provider.panel.palette.perceived.red.r, 150);
  });

  testWidgets('a four-color panel has no blue or green to measure', (
    tester,
  ) async {
    final frame = FakeFrame(displayType: 'bwry');
    await open(tester, await connectedProvider(frame));
    expect(field('blue.r'), findsNothing);
    expect(field('green.r'), findsNothing);
    expect(shown(tester, 'red.r'), '164');
    await type(tester, 'black.r', '30');
    await tap(tester, save);
    for (final ink in ['black', 'blue', 'green']) {
      expect(frame.paletteSettings[ink], {'r': 30, 'g': 20, 'b': 18});
    }
  });

  testWidgets('a gray panel has its black, white and gamma', (tester) async {
    final frame = FakeFrame(displayType: 'gc16')
      // As a frame sends 0.65, which it keeps as a float
      ..paletteSettings = {
        'black_y': 0.01,
        'white_y': 0.64999997615814209,
        'gamma': 1.5,
      };
    await open(tester, await connectedProvider(frame));
    expect(shown(tester, 'white_y'), '0.65');
    expect(canSave(tester), isFalse);
    await type(tester, 'gamma', '5');
    expect(find.text('Between 0.2 and 4'), findsOneWidget);
    await type(tester, 'gamma', '1,2');
    await type(tester, 'white_y', '0.005');
    expect(find.textContaining('brighter than black'), findsOneWidget);
    expect(canSave(tester), isFalse);
    await type(tester, 'white_y', '0.7');
    await tap(tester, save);
    expect(frame.paletteSettings, {
      'black_y': 0.01,
      'white_y': 0.7,
      'gamma': 1.2,
    });
  });

  testWidgets('leaving asks first, and reset brings the usual back', (
    tester,
  ) async {
    final frame = FakeFrame()
      ..paletteSettings = calibrationJson({
        ...usualCalibration('spectra6'),
        'white.b': 90,
      }, 'spectra6');
    await open(tester, await connectedProvider(frame));
    await tap(tester, find.text('Reset'));
    expect(shown(tester, 'white.b'), '200');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    await tap(tester, save);
    expect((frame.paletteSettings['white'] as Map)['b'], 200);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(CalibrationPage), findsNothing);
  });

  testWidgets('a frame that does not take it says so', (tester) async {
    final frame = FakeFrame();
    await open(tester, await connectedProvider(frame));
    await type(tester, 'red.r', '150');
    frame.unreachable = true;
    await tap(tester, save);
    expect(find.textContaining('Not saved'), findsOneWidget);
    expect(canSave(tester), isTrue);
  });

  testWidgets('is not there for a panel that dithers by itself', (
    tester,
  ) async {
    final frame = FakeFrame(displayType: 'skip-dithering');
    await pumpScreen(
      tester,
      await connectedProvider(frame),
      const PicturePage(),
    );
    await tester.pumpAndSettle();
    expect(find.text('Image processing'), findsOneWidget);
    expect(find.text('Calibration'), findsNothing);
  });

  group('of a sleeping frame', () {
    late FakeServer server;
    setUp(
      () => server = FakeServer()
        ..frameConfig = {'device_name': 'Study', 'auto_rotate': true}
        ..frameProcessing = {...FakeFrame.defaultProcessing},
    );

    Future<DeviceProvider> asleep(String displayType) async {
      server.frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'frame',
          'frame_id': 'aa:bb:cc',
          'width': 800,
          'height': 480,
          'display_type': displayType,
        },
      ];
      final signedIn = ServerProvider(
        client: server.client,
        now: () => server.now,
      );
      await signedIn.connect('nas.local', 'admin', 'pw');
      final provider = providerFor(FakeFrame());
      final stored = await StoredSettings.load(signedIn, (f) => f.single);
      provider.openStored(const Device(name: 'Study', host: 'frame'), stored!);
      return provider;
    }

    testWidgets('goes to the server', (tester) async {
      final provider = await asleep('spectra6');
      await open(tester, provider);
      await type(tester, 'yellow.g', '180');
      await tap(tester, save);
      expect(find.textContaining('Saved on your server'), findsOneWidget);
      expect(server.framePalette!['yellow'], {'r': 205, 'g': 180, 'b': 0});
      expect(provider.paletteSettings!['yellow'], {'r': 205, 'g': 180, 'b': 0});
      // What else it keeps stays
      expect(server.frameConfig!['device_name'], 'Study');
      expect(server.frameProcessing!['saturation'], isNotNull);
    });

    testWidgets('is not guessed for a panel the server does not know', (
      tester,
    ) async {
      await open(tester, await asleep(''));
      expect(find.textContaining('Wake the frame'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });
  });
}
