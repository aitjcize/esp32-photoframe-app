import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/wifi_qr.dart';
import '../services/wifi_save.dart';

class HotspotJoinDialog extends StatelessWidget {
  const HotspotJoinDialog({
    super.key,
    required this.ssid,
    required this.password,
  });

  final String ssid;
  final String password;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text("Join the frame's hotspot"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Wake the frame and join this network in WiFi settings.',
            ),
            if (defaultTargetPlatform == TargetPlatform.android)
              const Text(
                'ESP Frame needs location access and location services to check the network. Without them, open http://192.168.4.1 in a browser.',
              )
            else
              const Text(
                'Open the frame in ESP Frame or visit http://192.168.4.1.',
              ),
            const SizedBox(height: 16),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              // A fixed size: the dialog measures its content, which a
              // QrImageView can't report
              child: SizedBox.square(
                dimension: 180,
                child: QrImageView(data: wifiQrPayload(ssid, password)),
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              dense: true,
              title: const Text('Network'),
              subtitle: SelectableText(ssid),
            ),
            ListTile(
              dense: true,
              title: const Text('Password'),
              subtitle: SelectableText(password),
            ),
          ],
        ),
      ),
      actions: [
        if (defaultTargetPlatform == TargetPlatform.android)
          FutureBuilder<int>(
            future: androidSdkInt(),
            builder: (context, sdk) => (sdk.data ?? 0) < 30
                ? const SizedBox.shrink()
                : TextButton(
                    onPressed: () => saveWifiNetwork(ssid, password),
                    child: const Text('Save on this phone'),
                  ),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
