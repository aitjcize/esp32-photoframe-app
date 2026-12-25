// End-to-end flows: the whole app, with its real provider, API client and
// http stack, against a fake frame served on a loopback socket. Only what
// has no fake-able server behind it is replaced: mDNS discovery (a fake that
// "finds" the local server), the photo picker, and (off device) the plugins
// for storage and the image cache.
//
// Shared by two runners:
//  - integration_test/app_flows_test.dart, on a device or simulator:
//      flutter test integration_test -d <device>
//  - test/integration_flows_test.dart, headless in the regular suite:
//      flutter test test/integration_flows_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/screens/preview_screen.dart';
import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fake_discovery.dart';
import '../test/support/fake_frame.dart';
import '../test/support/fake_image_cache.dart';
import '../test/support/fake_image_picker.dart';

/// Defines the flows. [onDevice] is false when they run headless, where the
/// storage plugins are mocked and HTTP has to be let through to the socket.
void appFlows({required bool onDevice}) {
  late FakeFrame frame;
  late HttpServer server;

  setUp(() async {
    if (onDevice) {
      (await SharedPreferences.getInstance()).clear();
      await const FlutterSecureStorage().deleteAll();
    } else {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      // The headless test binding answers every HttpClient request 400.
      HttpOverrides.global = null;
      // No file system or database plugin for the real image cache.
      CachedNetworkImageProvider.defaultCacheManager = FakeImageCache();
    }
    frame = FakeFrame(deviceName: 'Living room', password: 'pw');
  });

  /// Lets real I/O (the socket, image decoding, isolates) run between
  /// frames until [done] holds.
  Future<void> waitFor(
    WidgetTester tester,
    bool Function() done,
    String what,
  ) async {
    for (var i = 0; i < 400; i++) {
      if (done()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    fail('Timed out waiting for $what');
  }

  Future<void> pumpUntil(WidgetTester tester, Finder finder) =>
      waitFor(tester, () => finder.evaluate().isNotEmpty, '$finder');

  /// Lets a route or sheet finish animating in before it is tapped: on a
  /// device a page still sliding in puts its buttons off the screen.
  Future<void> letAnimate(WidgetTester tester) => tester.pumpAndSettle();

  Future<void> tapThen(WidgetTester tester, Finder tap, Finder until) async {
    await tester.tap(tap);
    await pumpUntil(tester, until);
  }

  /// Starts the app on the device list, with the fake frame on a socket and
  /// discovery "finding" it there.
  Future<Device> startApp(WidgetTester tester) async {
    server = (await tester.runAsync(() => serveFake(frame.handle)))!;
    addTearDown(() => server.close(force: true));
    final device = Device(
      name: 'Fake frame',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
    );
    await tester.pumpWidget(
      PhotoFrameApp(
        router: buildRouter(
          createDiscovery: () => FakeDiscovery(found: [device]),
        ),
      ),
    );
    await pumpUntil(tester, find.text('Fake frame'));
    return device;
  }

  /// Adds the discovered frame, entering its password, and lands in the
  /// gallery.
  Future<void> addFrame(WidgetTester tester) async {
    await tapThen(
      tester,
      find.text('Fake frame'),
      find.text('Password required'),
    );
    await tester.enterText(find.byType(TextField), 'pw');
    await tapThen(tester, find.text('Connect'), find.text('Trips'));
    // Settled: the album's images listed and the page done animating in, so
    // a tap is not lost to the grid being rebuilt under it.
    await waitFor(
      tester,
      () => frame.requestsTo('GET', '/api/images').isNotEmpty,
      'the image list',
    );
    await pumpUntil(tester, find.byType(SliverGrid));
    await letAnimate(tester);
  }

  testWidgets('add a password-protected frame and browse its albums', (
    tester,
  ) async {
    final device = await startApp(tester);
    await addFrame(tester);

    expect(find.text('Living room'), findsOneWidget);
    final saved = await tester.runAsync(SavedDevices.load);
    expect(saved!.single.host, device.host);
    expect(saved.single.port, device.port);
    expect(saved.single.password, 'pw');

    // The first request went without a password and was refused; every
    // one after the password was entered carried it.
    expect(frame.requests.first.headers['authorization'], isNull);
    expect(
      frame.requests
          .skip(1)
          .every(
            (r) => r.headers['authorization'] == FakeFrame.authHeader('pw'),
          ),
      isTrue,
    );

    // Default holds two images and Trips one: wait for the Trips listing,
    // then for the grid to show just its one image
    bool askedForTrips() => frame
        .requestsTo('GET', '/api/images')
        .any((r) => r.url.queryParameters['album'] == 'Trips');
    expect(askedForTrips(), isFalse);
    await tester.tap(find.text('Trips'));
    await waitFor(tester, askedForTrips, 'the Trips image list');
    final tiles = find.descendant(
      of: find.byType(SliverGrid),
      matching: find.byType(GestureDetector),
    );
    await waitFor(
      tester,
      () => tiles.evaluate().length == 1,
      'the grid showing only the Trips image',
    );
  });

  testWidgets('show a stored image, make an album, rotate', (tester) async {
    await startApp(tester);
    await addFrame(tester);

    final tiles = find.descendant(
      of: find.byType(SliverGrid),
      matching: find.byType(GestureDetector),
    );
    await tapThen(tester, tiles.at(1), find.text('Show on frame'));
    await letAnimate(tester);
    await tapThen(
      tester,
      find.text('Show on frame'),
      find.text('The frame shows the new picture'),
    );
    await letAnimate(tester);
    expect(frame.currentImage, 'Default/b.epdgz');

    await tapThen(tester, find.text('New album'), find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Holidays');
    await tapThen(tester, find.text('Create'), find.text('Holidays'));
    await pumpUntil(tester, find.text('No photos in this album yet'));
    expect(frame.albums.keys, contains('Holidays'));

    await tester.tap(find.text('Next picture'));
    await waitFor(
      tester,
      () => frame.requestsTo('POST', '/api/rotate').isNotEmpty,
      'the frame to rotate',
    );
    // On from b to the next image of the enabled albums.
    expect(frame.currentImage, 'Trips/c.epdgz');
  });

  testWidgets('pick a photo, process it and upload it to the album', (
    tester,
  ) async {
    // The frame is a small panel so the dithering stays quick.
    frame.systemInfo
      ..['width'] = 80
      ..['height'] = 48;
    final photo = img.Image(width: 120, height: 72)
      ..clear(img.ColorRgb8(200, 60, 40));
    ImagePickerPlatform.instance = FakeImagePicker(null)
      ..several = [
        XFile.fromData(
          Uint8List.fromList(img.encodePng(photo)),
          name: 'beach.png',
          path: 'beach.png',
        ),
      ];
    await startApp(tester);
    await addFrame(tester);

    await tapThen(tester, find.text('Add photo'), find.text('Choose photos'));
    await letAnimate(tester);
    await tapThen(
      tester,
      find.text('Choose photos'),
      find.byType(PreviewScreen),
    );
    // Wait for the dithered preview, then upload.
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (w) => w is Image && w.filterQuality == FilterQuality.none,
      ),
    );
    await letAnimate(tester);
    await tester.tap(find.textContaining('Save to '));
    // Uploaded, and the editor closed back to the gallery.
    await waitFor(
      tester,
      () =>
          frame.uploads.isNotEmpty &&
          find.byType(PreviewScreen).evaluate().isEmpty,
      'the upload',
    );

    final upload = frame.uploads.single;
    expect(upload.album, 'Default');
    expect(gzip.decode(upload.part('image').bytes), hasLength(80 * 48 ~/ 2));
    expect(upload.part('thumbnail').filename, endsWith('.jpg'));
    expect(frame.albums['Default'], hasLength(3));
  });

  testWidgets('change settings and see the frame take them', (tester) async {
    await startApp(tester);
    await addFrame(tester);
    await tapThen(tester, find.text('Settings'), find.text('About this frame'));
    await letAnimate(tester);
    await tester.ensureVisible(find.text('About this frame')); // the last row
    await letAnimate(tester);
    await tapThen(
      tester,
      find.text('About this frame'),
      find.text('Frame name'),
    );

    await tapThen(tester, find.text('Frame name'), find.byType(AlertDialog));
    await tester.enterText(find.byType(TextField), 'Hallway');
    await tester.tap(find.text('Save'));
    await waitFor(
      tester,
      () => frame.config['device_name'] == 'Hallway',
      'the new name on the frame',
    );
    // Read back from the frame and shown.
    await pumpUntil(tester, find.widgetWithText(ListTile, 'Hallway'));

    await letAnimate(tester); // the name dialog closing
    await tapThen(tester, find.byType(BackButton), find.text('Auto rotate'));
    await letAnimate(tester);
    await tester.ensureVisible(find.text('Auto rotate'));
    await letAnimate(tester);
    final autoRotate = find.widgetWithText(SwitchListTile, 'Auto rotate');
    await tapThen(tester, find.text('Auto rotate'), autoRotate);
    await letAnimate(tester);
    await tester.tap(autoRotate);
    await waitFor(
      tester,
      () => frame.config['auto_rotate'] == false,
      'auto rotate off on the frame',
    );

    await tapThen(tester, find.byType(BackButton), find.text('Gallery'));
    await letAnimate(tester);
    await tapThen(tester, find.text('Gallery'), find.byType(SliverGrid));
  });

  testWidgets('set up a new frame from its hotspot', (tester) async {
    final ap = FakeSetupAp(info: {'device_name': 'Spare'});
    final apServer = (await tester.runAsync(() => serveFake(ap.handle)))!;
    addTearDown(() => apServer.close(force: true));

    // The setup hotspot lives at 192.168.4.1; route it to the local server.
    http.Client toAp() => _Redirect(
      http.Client(),
      InternetAddress.loopbackIPv4.address,
      apServer.port,
    );
    await http.runWithClient(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ProvisioningScreen(isIOS: true, bluetooth: null),
        ),
      );
      await tapThen(
        tester,
        find.text('I have joined it'),
        find.text('HomeNet'),
      );
      await tapThen(tester, find.text('HomeNet'), find.text('WiFi password'));
      await tester.enterText(
        find.widgetWithText(TextField, 'WiFi password'),
        'hunter22',
      );
      expect(find.text('Spare'), findsOneWidget);
      // On a phone the keyboard can cover the button: close it and scroll
      // the button into view before tapping
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Connect the frame'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect the frame'));
      await pumpUntil(tester, find.textContaining('configured successfully'));
    }, toAp);

    expect(ap.saves.single['ssid'], 'HomeNet');
    expect(ap.saves.single['password'], 'hunter22');
    expect(ap.saves.single['deviceName'], 'Spare');
  });
}

/// Sends every request to [host]:[port] instead of where it was addressed.
class _Redirect extends http.BaseClient {
  _Redirect(this._inner, this.host, this.port);

  final http.Client _inner;
  final String host;
  final int port;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final redirected = http.Request(
      request.method,
      request.url.replace(host: host, port: port),
    )..headers.addAll(request.headers);
    if (request is http.Request) redirected.bodyBytes = request.bodyBytes;
    return _inner.send(redirected);
  }

  @override
  void close() => _inner.close();
}
