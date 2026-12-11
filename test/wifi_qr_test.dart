import 'package:flutter_test/flutter_test.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';

void main() {
  test('reads a frame setup QR', () {
    final qr = parseWifiQr('WIFI:T:WPA;S:PhotoFrame - 15790;P:k7mp3xq9hd2w;;')!;
    expect(qr.ssid, 'PhotoFrame - 15790');
    expect(qr.password, 'k7mp3xq9hd2w');
    expect(qr.type, 'WPA');
  });

  test('fields in any order, escapes undone', () {
    final qr = parseWifiQr(r'WIFI:P:a\;b\:c\\d;S:My\,Net;T:WPA;H:false;;')!;
    expect(qr.ssid, 'My,Net');
    expect(qr.password, r'a;b:c\d');
  });

  test('an open network has no password', () {
    final qr = parseWifiQr('WIFI:T:nopass;S:PhotoFrame - 15790;;')!;
    expect(qr.password, '');
    expect(qr.type, 'nopass');
  });

  test('not a Wi-Fi QR', () {
    expect(parseWifiQr('https://example.com'), isNull);
    expect(parseWifiQr('WIFI:T:WPA;P:x;;'), isNull); // no SSID
  });

  test('a payload escapes what the parser unescapes', () {
    const ssid = r'My,Net;"x"', password = r'a;b:c\d';
    expect(
      wifiQrPayload(ssid, password),
      r'WIFI:T:WPA;S:My\,Net\;\"x\";P:a\;b\:c\\d;;',
    );
    final qr = parseWifiQr(wifiQrPayload(ssid, password))!;
    expect(qr.ssid, ssid);
    expect(qr.password, password);
  });
}
