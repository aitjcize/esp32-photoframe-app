/// A network the frame sees, from GET /api/wifi/scan
class WifiNetwork {
  final String ssid;
  final int rssi;
  final String auth;

  const WifiNetwork({required this.ssid, required this.rssi, this.auth = ''});

  factory WifiNetwork.fromJson(Map<String, dynamic> json) => WifiNetwork(
    ssid: json['ssid'] as String? ?? '',
    rssi: (json['rssi'] as num?)?.toInt() ?? -100,
    auth: json['auth'] as String? ?? '',
  );
}

/// What switching the frame's WiFi mode answered: whether it restarts, and
/// for the hotspot, its network and new password
class WifiModeResult {
  final bool restart;
  final String? hotspotSsid;
  final String? hotspotPassword;

  const WifiModeResult({
    required this.restart,
    this.hotspotSsid,
    this.hotspotPassword,
  });
}
