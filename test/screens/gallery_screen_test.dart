import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/ai_generation_screen.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/preview_screen.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_frame.dart';
import '../support/fake_image_picker.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Living room');
  });

  Future<DeviceProvider> open(
    WidgetTester tester, {
    Device device = const Device(name: 'frame', host: 'frame'),
    Size size = const Size(420, 900),
  }) async {
    final provider = await connectedProvider(frame, device: device);
    await pumpScreen(tester, provider, const GalleryScreen(), size: size);
    await tester.pumpAndSettle();
    return provider;
  }

  /// The grid tiles, in order, as the image URLs they show.
  List<String> grid() => [
    for (final (url, _) in imageLoads.loads)
      Uri.parse(url).queryParameters['filepath']!,
  ];

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder tiles() => find.descendant(
    of: find.byType(SliverGrid),
    matching: find.byType(GestureDetector),
  );

  testWidgets('opens on the first album with its thumbnails', (tester) async {
    await open(tester);
    expect(find.text('Living room'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Trips'), findsOneWidget);
    expect(tiles(), findsNWidgets(2));
    expect(grid(), ['Default/a.jpg', 'Default/b.jpg']);
    // The saved device takes the frame's own name.
    expect((await SavedDevices.load()).single.name, 'Living room');
  });

  testWidgets('thumbnails carry the frame password', (tester) async {
    frame.password = 'pw';
    await open(
      tester,
      device: const Device(name: 'f', host: 'frame', password: 'pw'),
    );
    expect(
      imageLoads.loads.first.$2!['authorization'],
      FakeFrame.authHeader('pw'),
    );
  });

  testWidgets('an image without a thumbnail shows the image itself', (
    tester,
  ) async {
    frame.albums['Default'] = ['legacy.bmp'];
    await open(tester);
    expect(grid().single, 'Default/legacy.bmp');
  });

  testWidgets('choosing an album shows its images', (tester) async {
    await open(tester);
    imageLoads.loads.clear();
    await tapAndSettle(tester, find.text('Trips'));
    expect(tiles(), findsOneWidget);
    expect(grid(), ['Trips/c.jpg']);
  });

  testWidgets('an empty album says so', (tester) async {
    frame.albums['Default'] = [];
    await open(tester);
    expect(find.text('No photos in this album yet'), findsOneWidget);
  });

  testWidgets('cached images show when the frame cannot list them', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'device_frame_images_Default': [
        jsonEncode({
          'filename': 'old.epdgz',
          'album': 'Default',
          'thumbnail': 'old.jpg',
        }),
      ],
    });
    frame.failures['GET /api/images'] = 500;
    await open(tester);
    expect(grid(), ['Default/old.jpg']);
    expect(find.textContaining('Failed to load images'), findsNothing);
  });

  testWidgets('a failed listing with nothing cached says so', (tester) async {
    frame.failures['GET /api/images'] = 500;
    await open(tester);
    expect(find.textContaining('Failed to load images'), findsOneWidget);
  });

  group('displaying', () {
    testWidgets('a confirmed tap shows the image on the frame', (tester) async {
      await open(tester);
      await tapAndSettle(tester, tiles().at(1));
      await tapAndSettle(tester, find.text('Show on frame'));
      expect(frame.currentImage, 'Default/b.epdgz');
      expect(find.text('The frame shows the new picture'), findsOneWidget);
    });

    testWidgets('a cancelled tap sends nothing', (tester) async {
      await open(tester);
      await tapAndSettle(tester, tiles().at(1));
      await tapAndSettle(tester, find.byType(CloseButton));
      expect(frame.requestsTo('POST', '/api/display'), isEmpty);
    });

    testWidgets('a refused display says why', (tester) async {
      frame.failures['POST /api/display'] = 500;
      await open(tester);
      await tapAndSettle(tester, tiles().first);
      await tapAndSettle(tester, find.text('Show on frame'));
      expect(find.textContaining('not updated: injected failure'), findsOne);
    });

    testWidgets('next image rotates the frame', (tester) async {
      await open(tester);
      await tapAndSettle(tester, find.text('Next picture'));
      expect(frame.currentImage, 'Default/b.epdgz');
      expect(find.text('The frame shows the new picture'), findsOneWidget);
    });
  });

  group('leaving while the frame draws', () {
    Future<void> leave(
      WidgetTester tester, {
      bool refused = false,
      bool gone = false,
    }) async {
      final provider = await open(tester);
      final drawn = Completer<void>();
      frame.drawn = drawn.future;
      await tester.tap(find.text('Next picture'));
      await tester.pump();
      expect(find.text('Updating…'), findsOneWidget);
      if (gone) {
        GoRouter.of(tester.element(find.byType(GalleryScreen))).go('/devices');
        await tester.pumpAndSettle();
        expect(find.byType(GalleryScreen), findsNothing);
      }
      provider.disconnect();
      refused
          ? drawn.completeError(http.ClientException('connection lost'))
          : drawn.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    for (final gone in [false, true]) {
      final when = gone ? 'afterwards' : 'on the way out';
      testWidgets('says nothing if that works, $when', (tester) async {
        await leave(tester, gone: gone);
        expect(find.byType(SnackBar), findsNothing);
        expect(frame.currentImage, 'Default/b.epdgz');
      });

      testWidgets('names the frame if that fails, $when', (tester) async {
        await leave(tester, gone: gone, refused: true);
        expect(
          find.textContaining('Living room was not updated: '),
          findsOneWidget,
        );
        expect(find.textContaining('connection lost'), findsOneWidget);
      });
    }
  });

  group('selection', () {
    testWidgets('a long press starts selecting, taps add and remove', (
      tester,
    ) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await tapAndSettle(tester, tiles().at(1));
      expect(find.text('2 selected'), findsOneWidget);
      await tapAndSettle(tester, tiles().at(1));
      expect(find.text('1 selected'), findsOneWidget);
      // A tap opens no photo while selecting.
      expect(find.text('Show on frame'), findsNothing);
      await tapAndSettle(
        tester,
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Icons.close),
        ),
      );
      expect(find.text('Living room'), findsOneWidget);
    });

    testWidgets('select all toggles every image', (tester) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tapAndSettle(tester, find.byTooltip('Select all'));
      expect(find.text('Living room'), findsOneWidget);
    });

    testWidgets('select all keeps what is selected in another album', (
      tester,
    ) async {
      frame.albums['Trips']!.add('d.epdgz');
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, tiles().at(1));
      await tapAndSettle(tester, find.text('Trips'));
      // As many as this album has, but none of it
      await tapAndSettle(tester, find.byTooltip('Select all'));
      expect(find.text('4 selected'), findsOneWidget);
      await tapAndSettle(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
    });

    testWidgets('deleting the selection removes those images', (tester) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Delete selected'));
      expect(find.text('Delete this photo?'), findsOneWidget);
      await tapAndSettle(tester, find.text('Delete'));
      expect(frame.albums['Default'], ['b.epdgz']);
      expect(find.text('Deleted 1 photo'), findsOneWidget);
      expect(tiles(), findsOneWidget);
    });

    testWidgets('images the frame would not delete are not counted', (
      tester,
    ) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Select all'));
      frame.failures['POST /api/delete'] = 500;
      await tapAndSettle(tester, find.byTooltip('Delete selected'));
      await tapAndSettle(tester, find.text('Delete'));
      expect(find.text('Deleted 0 photos'), findsOneWidget);
    });

    testWidgets('moving the selection files it under the album picked', (
      tester,
    ) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Move selected'));
      // The album being viewed is not offered.
      expect(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.byType(SimpleDialogOption),
        ),
        findsOneWidget,
      );
      await tapAndSettle(
        tester,
        find.widgetWithText(SimpleDialogOption, 'Trips'),
      );
      expect(frame.albums['Default'], ['b.epdgz']);
      expect(frame.albums['Trips'], ['c.epdgz', 'a.epdgz']);
      expect(find.text('Moved 1 photo to Trips'), findsOneWidget);
      expect(tiles(), findsOneWidget);
      expect(find.text('Living room'), findsOneWidget);
    });

    testWidgets('a refused move says why', (tester) async {
      frame.albums['Trips']!.add('a.epdgz');
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Select all'));
      await tapAndSettle(tester, find.byTooltip('Move selected'));
      await tapAndSettle(
        tester,
        find.widgetWithText(SimpleDialogOption, 'Trips'),
      );
      expect(
        find.text(
          'Moved 1 of 2 photos to Trips: '
          'That album has an image of the same name',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a selection kept across albums is offered the album viewed', (
      tester,
    ) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, find.byTooltip('Move selected'));
      expect(find.widgetWithText(SimpleDialogOption, 'Trips'), findsOneWidget);
      expect(find.widgetWithText(SimpleDialogOption, 'Default'), findsNothing);
    });

    testWidgets('images already in the album picked are left alone', (
      tester,
    ) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, tiles().first);
      expect(find.text('2 selected'), findsOneWidget);
      await tapAndSettle(tester, find.byTooltip('Move selected'));
      await tapAndSettle(
        tester,
        find.widgetWithText(SimpleDialogOption, 'Trips'),
      );
      expect(frame.requestsTo('POST', '/api/move'), hasLength(1));
      expect(frame.albums['Trips'], ['c.epdgz', 'a.epdgz']);
      expect(find.text('Moved 1 photo to Trips'), findsOneWidget);
    });

    testWidgets('dismissing the album list moves nothing', (tester) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Move selected'));
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      expect(frame.requestsTo('POST', '/api/move'), isEmpty);
    });

    testWidgets('a cancelled delete keeps the selection', (tester) async {
      await open(tester);
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.byTooltip('Delete selected'));
      await tapAndSettle(tester, find.text('Cancel'));
      expect(find.text('1 selected'), findsOneWidget);
      expect(frame.requestsTo('POST', '/api/delete'), isEmpty);
    });
  });

  group('albums', () {
    testWidgets('a new album is created and opened', (tester) async {
      await open(tester);
      await tapAndSettle(tester, find.text('New album'));
      await tester.enterText(find.byType(TextField), '  Holidays ');
      await tapAndSettle(tester, find.text('Create'));
      expect(frame.albums.keys, contains('Holidays'));
      expect(find.text('Holidays'), findsOneWidget);
      expect(find.text('No photos in this album yet'), findsOneWidget);
    });

    testWidgets('a blank or cancelled name creates nothing', (tester) async {
      await open(tester);
      await tapAndSettle(tester, find.text('New album'));
      await tapAndSettle(tester, find.text('Create'));
      await tapAndSettle(tester, find.text('New album'));
      await tester.enterText(find.byType(TextField), 'X');
      await tapAndSettle(tester, find.text('Cancel'));
      expect(frame.requestsTo('POST', '/api/albums'), isEmpty);
    });

    testWidgets('a refused album says why', (tester) async {
      frame.failures['POST /api/albums'] = 400;
      await open(tester);
      await tapAndSettle(tester, find.text('New album'));
      await tester.enterText(find.byType(TextField), 'X');
      await tapAndSettle(tester, find.text('Create'));
      expect(find.textContaining('Failed to create album'), findsOneWidget);
    });

    testWidgets('Default cannot be deleted; others can, once confirmed', (
      tester,
    ) async {
      await open(tester);
      expect(find.byTooltip('Delete this album'), findsNothing);
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, find.byTooltip('Delete this album'));
      expect(find.text('Delete album "Trips" and all its images?'), findsOne);
      await tapAndSettle(tester, find.text('Delete'));
      expect(frame.albums.keys, ['Default']);
      expect(find.text('Trips'), findsNothing);
      // The deleted album was open: the first one opens instead.
      expect(tiles(), findsNWidgets(2));
    });

    testWidgets('a refused album delete says why', (tester) async {
      frame.failures['DELETE /api/albums'] = 500;
      await open(tester);
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, find.byTooltip('Delete this album'));
      await tapAndSettle(tester, find.text('Delete'));
      expect(find.textContaining('Failed to delete album'), findsOneWidget);
    });

    testWidgets('the switch turns auto-rotation off for an album', (
      tester,
    ) async {
      await open(tester);
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, find.byType(Switch));
      expect(frame.albumEnabled['Trips'], isFalse);
      expect(find.text('Auto-rotation disabled for "Trips"'), findsOneWidget);
      await tapAndSettle(tester, find.byType(Switch));
      expect(find.text('Auto-rotation enabled for "Trips"'), findsOneWidget);
    });

    testWidgets('a refused toggle is undone', (tester) async {
      frame.failures['PUT /api/albums/enabled'] = 500;
      await open(tester);
      await tapAndSettle(tester, find.byType(Switch));
      expect(find.textContaining('Failed to update album'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, true);
    });
  });

  group('battery', () {
    for (final (level, charging, icon) in [
      (80, false, Icons.battery_full),
      (60, false, Icons.battery_5_bar),
      (30, false, Icons.battery_3_bar),
      (10, false, Icons.battery_1_bar),
      (10, true, Icons.battery_charging_full),
    ]) {
      testWidgets('$level%${charging ? ' charging' : ''} shows $icon', (
        tester,
      ) async {
        frame.battery!
          ..['battery_level'] = level
          ..['charging'] = charging;
        await open(tester);
        expect(find.byIcon(icon), findsOneWidget);
        expect(find.text('$level%'), findsOneWidget);
      });
    }

    testWidgets('a board without a battery shows no icon', (tester) async {
      frame.battery!['battery_connected'] = false;
      await open(tester);
      expect(find.byIcon(Icons.battery_full), findsNothing);
      expect(find.text('80%'), findsNothing);
    });
  });

  testWidgets('a firmware update shows in place of the next picture', (
    tester,
  ) async {
    final provider = await open(tester);
    expect(find.text('Next picture'), findsOneWidget);

    frame.otaStatus = [
      {'state': 'installing', 'progress_percent': 42},
    ];
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(find.text('Updating the firmware, 42%'), findsOneWidget);
    expect(find.text('Next picture'), findsNothing);
    double? bar() => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;
    expect(bar(), 0.42);

    frame.otaStatus = [
      {'state': 'success', 'progress_percent': 100},
    ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    frame.unreachable = true;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(seconds: 2));
    }
    // Still here, though it hasn't answered for longer than one gets
    expect(find.text('Restarting with the new firmware…'), findsOneWidget);
    expect(bar(), isNull);
    expect(provider.device, isNotNull);

    frame
      ..unreachable = false
      ..otaStatus = [
        {'state': 'idle'},
      ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('On the frame now'), findsOneWidget);
    expect(find.text('Next picture'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  group('leaving', () {
    testWidgets('a frame that goes offline sends the user back', (
      tester,
    ) async {
      final provider = await open(tester);
      frame.unreachable = true;
      // Two missed keep-alives.
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/devices')), findsOneWidget);
      expect(find.text('The frame went offline'), findsOneWidget);
      expect(provider.device, isNull);
    });

    testWidgets('a frame that wants a password says so on the way back', (
      tester,
    ) async {
      await open(tester);
      frame.password = 'set-elsewhere';
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/devices')), findsOneWidget);
      expect(find.textContaining('This frame needs a password'), findsOne);
    });

    testWidgets('a lockout stays and says how long, once', (tester) async {
      await open(tester);
      frame.failures['POST /api/keep_alive'] = 429;
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/devices')), findsNothing);
      expect(find.textContaining('refusing requests'), findsOneWidget);
    });
  });

  group('adding images', () {
    late FakeImagePicker picker;
    final photo = Uint8List.fromList(tinyPng);
    // The editor's label-and-dropdown rows need more than a phone's width in
    // the test font, whose glyphs are all em-square.
    const wide = Size(1000, 1000);

    XFile picked(String name, [Uint8List? bytes]) =>
        XFile.fromData(bytes ?? photo, name: name, path: name);

    setUp(() {
      picker = FakeImagePicker(photo, name: 'IMG_1.png')
        ..several = [picked('IMG_1.png')];
      ImagePickerPlatform.instance = picker;
    });

    testWidgets('a picked photo opens the editor for the open album', (
      tester,
    ) async {
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Trips'));
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Choose photos'));
      final preview = tester.widget<PreviewScreen>(find.byType(PreviewScreen));
      expect(preview.filename, 'IMG_1.png');
      expect(preview.album, 'Trips');
      expect(preview.imageBytes, photo);
      expect(preview.initialSettings!['toneMode'], 'contrast');

      // An upload brings the album up to date.
      frame.albums['Trips']!.add('new.epdgz');
      Navigator.of(tester.element(find.byType(PreviewScreen))).pop(true);
      await tester.pumpAndSettle();
      expect(tiles(), findsNWidgets(2));
    });

    testWidgets('the camera can be used too', (tester) async {
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Take a photo'));
      expect(picker.sources, [ImageSource.camera]);
      expect(find.byType(PreviewScreen), findsOneWidget);
    });

    testWidgets('a cancelled pick opens nothing', (tester) async {
      picker.several = [];
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Choose photos'));
      expect(find.byType(PreviewScreen), findsNothing);
    });

    /// Lets the image decoding and the isolates run, until [text] is shown.
    Future<void> until(WidgetTester tester, String text) async {
      await letWork(
        tester,
        steps: 200,
        done: () => find.textContaining(text).evaluate().isNotEmpty,
      );
      expect(find.textContaining(text), findsOne);
    }

    /// Picks [photos] for the album Trips.
    Future<void> pickSeveral(WidgetTester tester, List<XFile> photos) async {
      frame.systemInfo.addAll({'width': 40, 'height': 24});
      picker.several = photos;
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Choose photos'));
      expect(find.text('Save ${photos.length} photos to'), findsOne);
      await tester.tap(find.widgetWithText(SimpleDialogOption, 'Trips'));
      await tester.pump();
    }

    testWidgets('several photos are saved in the album chosen', (tester) async {
      await pickSeveral(tester, [picked('1.png'), picked('2.png')]);
      await until(tester, 'Saved 2 photos in Trips');
      await tester.pumpAndSettle();
      expect(frame.uploads.map((u) => u.album), ['Trips', 'Trips']);
      for (final upload in frame.uploads) {
        // 4 bits for each pixel of the panel
        expect(
          gzip.decode(upload.part('image').bytes),
          hasLength(40 * 24 ~/ 2),
        );
        expect(upload.part('thumbnail').bytes, isNotEmpty);
      }
      expect(tiles(), findsNWidgets(3)); // of Trips, which is open now
    });

    testWidgets('one that is no photo is left out and named', (tester) async {
      await pickSeveral(tester, [
        picked('odd.png', Uint8List.fromList([1, 2, 3])),
        picked('2.png'),
      ]);
      await until(tester, 'Saved 1 of 2 photos');
      expect(find.text('Not readable as photos: odd.png'), findsOne);
      expect(frame.uploads, hasLength(1));
      await tapAndSettle(tester, find.text('OK'));
      expect(tiles(), findsNWidgets(2));
    });

    testWidgets('a full frame stops the rest', (tester) async {
      frame.refusals['POST /api/upload'] = 'Not enough storage';
      await pickSeveral(tester, [picked('1.png'), picked('2.png')]);
      await until(tester, 'Saved 0 of 2 photos');
      expect(find.text('Stopped: Not enough storage'), findsOne);
      expect(frame.requestsTo('POST', '/api/upload'), hasLength(1));
      await tapAndSettle(tester, find.text('OK'));
    });

    testWidgets('it can be stopped', (tester) async {
      final gate = Completer<void>();
      await pickSeveral(tester, [picked('1.png'), picked('2.png')]);
      frame.gate = gate.future;
      await tester.tap(find.text('Stop'));
      await tester.pump();
      expect(find.text('Stopping after this one…'), findsOne);
      gate.complete();
      frame.gate = null;
      await letWork(
        tester,
        steps: 200,
        done: () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(frame.uploads.length, lessThan(2));
      expect(
        find.text(
          frame.uploads.isEmpty ? 'No photos saved' : 'Saved 1 photo in Trips',
        ),
        findsOne,
      );
    });

    testWidgets('without storage a photo can only be shown', (tester) async {
      frame.systemInfo['sdcard_inserted'] = false;
      await open(tester, size: wide);
      expect(find.text('No SD card'), findsOne);
      expect(find.text('New album'), findsNothing);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Choose a photo'));
      expect(picker.sources, [ImageSource.gallery]);
      expect(find.text('Show now'), findsOne);
      expect(find.textContaining('Save to'), findsNothing);
    });

    testWidgets('an AI image goes to the editor', (tester) async {
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Create one with AI'));
      expect(find.byType(AiGenerationScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(AiGenerationScreen))).pop(photo);
      await tester.pumpAndSettle();
      final preview = tester.widget<PreviewScreen>(find.byType(PreviewScreen));
      expect(preview.filename, startsWith('ai-generated-'));
      expect(preview.album, 'Default');
      Navigator.of(tester.element(find.byType(PreviewScreen))).pop(true);
      await tester.pumpAndSettle();
      expect(find.byType(PreviewScreen), findsNothing);
    });

    testWidgets('backing out of AI generation opens nothing', (tester) async {
      await open(tester, size: wide);
      await tapAndSettle(tester, find.text('Add photo'));
      await tapAndSettle(tester, find.text('Create one with AI'));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(PreviewScreen), findsNothing);
    });
  });

  group('a sleeping frame that can be woken', () {
    late FakeBle ble;

    setUp(() {
      frame.systemInfo.addAll(fakeRadioInfo);
      UniversalBle.setInstance(ble = FakeBle());
      ble.onPress = (_) => frame.unreachable = false;
    });

    testWidgets('keeps the gallery open and says so once', (tester) async {
      final provider = await open(tester);
      frame.unreachable = true;
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(find.textContaining('The frame is asleep'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(find.textContaining('The frame is asleep'), findsNothing);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(provider.device, isNotNull);
      expect(ble.calls, isEmpty);
    });

    testWidgets('a next picture the frame cannot fetch says why', (
      tester,
    ) async {
      frame.refusals['POST /api/rotate'] = 'HTTP 404 from the image URL';
      await open(tester);
      await tester.tap(find.text('Next picture'));
      await tester.pumpAndSettle();
      expect(
        find.text('The frame was not updated: HTTP 404 from the image URL'),
        findsOneWidget,
      );
    });

    testWidgets('wakes for next image', (tester) async {
      await open(tester);
      frame.unreachable = true;
      await tester.tap(find.text('Next picture'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text('The frame shows the new picture'), findsOneWidget);
      expect(frame.requestsTo('POST', '/api/rotate'), hasLength(2));
    });

    testWidgets('left asleep, is asked about once for a whole selection', (
      tester,
    ) async {
      await open(tester);
      frame.unreachable = true;
      ble.on = false;
      await tester.longPress(tiles().first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, tiles().at(1));
      await tapAndSettle(tester, find.byTooltip('Delete selected'));
      await tapAndSettle(tester, find.text('Delete'));
      expect(find.text('Turn on Bluetooth and try again.'), findsOneWidget);
      await tapAndSettle(tester, find.text('Cancel'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('Deleted 0 photos: The frame'), findsOne);
      expect(find.text('2 selected'), findsOneWidget);
      expect(frame.albums['Default'], hasLength(2));
    });

    testWidgets('wakes for an album only when nothing of it is cached', (
      tester,
    ) async {
      await open(tester);
      frame.unreachable = true;
      ble.on = false;
      await tapAndSettle(tester, find.text('Default'));
      expect(find.byType(AlertDialog), findsNothing);
      // The album's spinner never settles
      await tester.tap(find.text('Trips'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      await tapAndSettle(tester, find.text('Cancel'));
    });
  });

  group('describeMoveFailure', () {
    test("the frame's own refusals are passed on", () {
      const refusals = {
        'Image not found': 404,
        'Album not found': 404,
        'Storage not found': 404,
        'That album has an image of the same name': 409,
      };
      refusals.forEach((body, status) {
        expect(describeMoveFailure(ApiException(status, body)), body);
      });
    });

    test('firmware without the move route is told to update', () {
      const update = "update the frame's firmware to move images";
      expect(
        describeMoveFailure(const ApiException(404, 'This URI does not exist')),
        update,
      );
      expect(describeMoveFailure(const ApiException(302, '')), update);
      expect(describeMoveFailure(const ApiException(405, '')), update);
    });

    test('anything else says what it can', () {
      expect(
        describeMoveFailure(const ApiException(500, '')),
        'the frame answered with HTTP 500',
      );
      expect(describeMoveFailure(Exception('offline')), 'Exception: offline');
    });
  });
}
