import 'dart:convert';
import 'dart:io';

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

/// Whether [host] is an IP address of a local network.
bool isLocalAddress(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }
  return (b[0] & 0xfe) == 0xfc; // IPv6 unique local, fc00::/7
}

/// Whether [host] is a name or address in a Tailscale network, which answers
/// anywhere: https://tailscale.com/kb/1015
bool isOverTailscale(String host) {
  final b = InternetAddress.tryParse(host)?.rawAddress;
  if (b == null) return host.toLowerCase().endsWith('.ts.net');
  return b.length == 4
      ? b[0] == 100 && b[1] >= 64 && b[1] < 128
      : _tailscaleV6.indexed.every((e) => b[e.$1] == e.$2);
}

// fd7a:115c:a1e0::/48, among the unique local addresses
const _tailscaleV6 = [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0];

/// Whether [host] can only be found on the network it is on.
bool isHomeOnly(String host) =>
    !isOverTailscale(host) &&
    (isLocalAddress(host) ||
        host.toLowerCase().endsWith('.local') ||
        !host.contains(RegExp('[.:]')));
