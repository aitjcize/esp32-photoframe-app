import 'package:esp32_photoframe_app/screens/wifi_qr_scan_screen.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late List<WifiQr?> results;

  setUp(() {
    resetStorage();
    results = [];
  });

  Future<void> open(WidgetTester tester) => pumpPushed<WifiQr>(
    tester,
    providerFor(FakeFrame()),
    const WifiQrScanScreen(hotspotName: 'PhotoFrame - 1A2B'),
    results,
  );

  /// Hands [values] to the scanner's detection callback, as the camera would.
  Future<void> detect(WidgetTester tester, List<String?> values) async {
    tester.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!(
      BarcodeCapture(barcodes: [for (final v in values) Barcode(rawValue: v)]),
    );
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
      null,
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
    final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
    const capture = BarcodeCapture(barcodes: [Barcode(rawValue: 'WIFI:S:A;;')]);
    scanner.onDetect!(capture);
    scanner.onDetect!(capture);
    await tester.pumpAndSettle();
    expect(results, hasLength(1));
  });

  testWidgets('backing out returns nothing', (tester) async {
    await open(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(results, [null]);
  });
}
