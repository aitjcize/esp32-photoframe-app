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
}
