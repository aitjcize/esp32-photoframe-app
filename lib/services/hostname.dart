import 'dart:convert';

/// The frame's mDNS name for [deviceName], as sanitize_hostname() in the
/// firmware makes it: lowercase letters and digits, one hyphen for each run of
/// anything else (each byte of a non-ASCII character counts), none leading or
/// trailing, at most 63 characters, "photoframe" when nothing is left.
String mdnsHostname(String deviceName, {int maxLength = 63}) {
  final out = StringBuffer();
  var lastWasHyphen = false;
  for (final byte in utf8.encode(deviceName)) {
    if (out.length >= maxLength) break;
    final c = String.fromCharCode(byte);
    if (RegExp('[A-Za-z0-9]').hasMatch(c)) {
      out.write(c.toLowerCase());
      lastWasHyphen = false;
    } else if (!lastWasHyphen && out.isNotEmpty) {
      out.write('-');
      lastWasHyphen = true;
    }
  }
  var host = out.toString();
  if (host.endsWith('-')) host = host.substring(0, host.length - 1);
  return host.isEmpty
      ? 'photoframe'.substring(0, maxLength.clamp(0, 10))
      : host;
}
