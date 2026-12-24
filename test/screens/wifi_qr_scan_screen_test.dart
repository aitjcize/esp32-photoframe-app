import 'dart:typed_data';

import 'package:esp32_photoframe_app/screens/wifi_qr_scan_screen.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late List<WifiQr?> results;
  late ValueChanged<BarcodeCapture> onDetect;

  setUp(() {
    resetStorage();
    results = [];
    // A stand-in for the camera view takes the screen's detection callback.
    WifiQrScanScreen.testScanner = (callback) {
      onDetect = callback;
      return const SizedBox();
    };
  });

  tearDown(() => WifiQrScanScreen.testScanner = null);

  testWidgets('over Bluetooth it does not talk of joining a hotspot', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: WifiQrScanScreen(
          hotspotName: 'PhotoFrame - 1A2B',
          viaBluetooth: true,
        ),
      ),
    );
    expect(find.text('Confirm this is your frame'), findsOneWidget);
    expect(find.textContaining('connect WiFi'), findsNothing);
    expect(find.textContaining('stays on its current network'), findsOneWidget);
  });

  Future<void> open(WidgetTester tester) => pumpPushed<WifiQr>(
    tester,
    providerFor(FakeFrame()),
    const WifiQrScanScreen(hotspotName: 'PhotoFrame - 1A2B'),
    results,
  );

  /// One camera frame holding QR codes with [texts], as the engine reports it.
  BarcodeCapture capture(List<String> texts) => BarcodeCapture(
    barcodes: [
      for (final text in texts)
        Barcode(
          format: BarcodeFormat.qrCode,
          text: text,
          bytes: Uint8List(0),
          position: const BarcodePosition(
            topLeft: Offset.zero,
            topRight: Offset.zero,
            bottomRight: Offset.zero,
            bottomLeft: Offset.zero,
          ),
        ),
    ],
    imageSize: const Size(640, 480),
    time: DateTime(2026),
  );

  /// Hands [texts] to the scanner's detection callback, as the camera would.
  Future<void> detect(WidgetTester tester, List<String> texts) async {
    onDetect(capture(texts));
    await tester.pumpAndSettle();
  }

  testWidgets('names the hotspot whose code to scan', (tester) async {
    await open(tester);
    expect(find.textContaining("PhotoFrame - 1A2B's screen"), findsOneWidget);
  });

  testWidgets('returns the first Wi-Fi code among the barcodes', (
    tester,
  ) async {
    await open(tester);
    await detect(tester, [
      '',
      'https://example.com',
      'WIFI:T:WPA;S:PhotoFrame - 1A2B;P:setup123;;',
    ]);
    final qr = results.single!;
    expect(qr.ssid, 'PhotoFrame - 1A2B');
    expect(qr.password, 'setup123');
    expect(qr.type, 'WPA');
  });

  testWidgets('keeps scanning past codes that are not Wi-Fi', (tester) async {
    await open(tester);
    await detect(tester, ['hello']);
    expect(results, isEmpty);
    expect(find.byType(WifiQrScanScreen), findsOneWidget);
  });

  testWidgets('a second detection after the first is ignored', (tester) async {
    await open(tester);
    final frame = capture(['WIFI:S:A;;']);
    onDetect(frame);
    onDetect(frame);
    await tester.pumpAndSettle();
    expect(results, hasLength(1));
  });

  testWidgets('backing out returns nothing', (tester) async {
    await open(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(results, [null]);
  });

  testWidgets('scans with the zxing camera view, for QR codes only', (
    tester,
  ) async {
    WifiQrScanScreen.testScanner = null;
    await tester.pumpWidget(
      const MaterialApp(home: WifiQrScanScreen(hotspotName: 'PhotoFrame')),
    );
    final scanner = tester.widget<BarcodeScanner>(find.byType(BarcodeScanner));
    expect(scanner.controller!.formats, {BarcodeFormat.qrCode});
    expect(scanner.onDetect, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
