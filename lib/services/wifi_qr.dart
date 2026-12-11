/// A Wi-Fi network from a `WIFI:` QR code, the format a frame's setup screen
/// shows (and phone cameras join from): `WIFI:T:WPA;S:<ssid>;P:<password>;;`.
class WifiQr {
  final String ssid;
  final String password;

  /// `WPA`, `WEP`, `nopass`, or empty when the code doesn't say.
  final String type;

  const WifiQr({required this.ssid, required this.password, this.type = ''});
}

/// Parse a `WIFI:` QR payload, or null if [raw] isn't one. Fields may come in
/// any order; `\` escapes `\ ; , : "` in values.
WifiQr? parseWifiQr(String raw) {
  if (!raw.toUpperCase().startsWith('WIFI:')) return null;
  final fields = <String, String>{};
  var key = StringBuffer();
  var value = StringBuffer();
  var inValue = false;
  final body = raw.substring(5);
  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (c == '\\' && i + 1 < body.length) {
      (inValue ? value : key).write(body[++i]);
    } else if (!inValue && c == ':') {
      inValue = true;
    } else if (c == ';') {
      if (inValue) fields[key.toString().toUpperCase()] = value.toString();
      key = StringBuffer();
      value = StringBuffer();
      inValue = false;
    } else {
      (inValue ? value : key).write(c);
    }
  }
  final ssid = fields['S'];
  if (ssid == null || ssid.isEmpty) return null;
  return WifiQr(
    ssid: ssid,
    password: fields['P'] ?? '',
    type: fields['T'] ?? '',
  );
}

/// The `WIFI:` payload for joining [ssid] with [password], the reserved
/// characters escaped as the frame's own QR codes do
String wifiQrPayload(String ssid, String password) {
  String esc(String s) =>
      s.replaceAllMapped(RegExp(r'[\\;,:"]'), (m) => '\\${m[0]}');
  return 'WIFI:T:WPA;S:${esc(ssid)};P:${esc(password)};;';
}
