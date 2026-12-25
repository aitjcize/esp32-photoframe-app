/// A frame's place on a tailnet, as `/api/tailscale` tells it.
class TailscaleStatus {
  const TailscaleStatus({
    required this.state,
    this.canForget = false,
    this.ip = '',
    this.loginUrl,
  });

  final String state;

  /// Whether it holds keys of a tailnet
  final bool canForget;
  final String ip;

  /// Where the owner lets it into their tailnet. Never logged or kept.
  final Uri? loginUrl;

  factory TailscaleStatus.fromJson(Map<String, dynamic> json) {
    final state = json['state'] as String? ?? '';
    final url = json['login_url'];
    return TailscaleStatus(
      state: state,
      canForget: json['can_forget'] == true,
      ip: json['ip'] as String? ?? '',
      // Nowhere else, whatever the frame says
      loginUrl:
          state == 'login' &&
              url is String &&
              url.startsWith('https://login.tailscale.com/')
          ? Uri.tryParse(url)
          : null,
    );
  }

  String get says => switch (state) {
    'off' => 'Off',
    'paused' => 'Paused while the frame is a hotspot',
    'waiting' => 'Waiting for WiFi…',
    'connecting' => 'Connecting…',
    'login' => 'Sign in to add this frame to your tailnet',
    'connected' => 'Connected',
    'error' => 'The connection failed. Check the WiFi, or restart the frame.',
    'erase_failed' =>
      'The frame could not read or erase its keys. Restart it, or forget the '
          'tailnet again.',
    _ => state,
  };
}
