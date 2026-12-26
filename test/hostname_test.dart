import 'package:esp32_photoframe_app/services/hostname.dart';
import 'package:flutter_test/flutter_test.dart';

// The cases of the firmware's own test (host_tests/test_hostname.cpp)
void main() {
  test('lowercase with single hyphens', () {
    const cases = {
      'Living Room PhotoFrame': 'living-room-photoframe',
      'PhotoFrame': 'photoframe',
      'frame-2': 'frame-2',
      'A  &  B': 'a-b',
      '  Leading': 'leading',
      'Trailing!!': 'trailing',
      'Café Frame': 'caf-frame',
      'x_y.z': 'x-y-z',
      'Living_Room': 'living-room',
      '123': '123',
    };
    cases.forEach((name, host) => expect(mdnsHostname(name), host));
  });

  test('photoframe when nothing is left', () {
    expect(mdnsHostname(''), 'photoframe');
    expect(mdnsHostname('!!!'), 'photoframe');
    expect(mdnsHostname('家'), 'photoframe');
  });

  test('stops at the length the frame holds', () {
    expect(mdnsHostname('abcdefgh', maxLength: 4), 'abcd');
    expect(mdnsHostname('abc def', maxLength: 4), 'abc');
    expect(mdnsHostname('a' * 80), hasLength(63));
  });

  test('which addresses only work at home', () {
    for (final host in [
      'homeassistant.local',
      'NAS.LOCAL',
      'nas',
      '192.168.1.4',
      '10.0.0.4',
      '172.20.0.4',
      'fd00::4',
    ]) {
      expect(isHomeOnly(host), isTrue, reason: host);
    }
    for (final host in [
      'nas.tail1234.ts.net',
      '100.64.0.4',
      'photos.example.com',
      '172.32.0.4',
      'fd7a:115c:a1e0::4',
    ]) {
      expect(isHomeOnly(host), isFalse, reason: host);
    }
  });
}
