import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart';

import '../services/wifi_qr.dart';

/// Scans the "Scan to connect WiFi" QR code on a frame's setup screen and
/// returns the network it names (with the setup hotspot's password), or null
/// if the user backs out.
class WifiQrScanScreen extends StatefulWidget {
  final String hotspotName;

  /// Replaces the camera view, which never settles in a widget test.
  @visibleForTesting
  static Widget Function(ValueChanged<BarcodeCapture> onDetect)? testScanner;

  const WifiQrScanScreen({super.key, required this.hotspotName});

  @override
  State<WifiQrScanScreen> createState() => _WifiQrScanScreenState();
}

class _WifiQrScanScreenState extends State<WifiQrScanScreen> {
  final _controller = ScannerController(formats: {BarcodeFormat.qrCode});
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      final qr = parseWifiQr(barcode.text);
      if (qr != null) {
        _done = true;
        Navigator.of(context).pop(qr);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan the frame\'s QR code')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'Point the camera at the "Scan to connect WiFi" QR code on '
              '${widget.hotspotName}\'s screen.',
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child:
                WifiQrScanScreen.testScanner?.call(_onDetect) ??
                BarcodeScanner(controller: _controller, onDetect: _onDetect),
          ),
        ],
      ),
    );
  }
}
