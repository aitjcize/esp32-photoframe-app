import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:flutter/material.dart';

import '../../models/config.dart';

bool _isIpv4(String text) =>
    InternetAddress.tryParse(text)?.type == InternetAddressType.IPv4;

/// How the frame gets its address. Pops with the change to save: a fixed
/// address whole, as the frame takes it only with all three parts.
class IpAddressDialog extends StatefulWidget {
  const IpAddressDialog({super.key, required this.config, this.current = ''});

  final DeviceConfig config;

  /// The address the frame has now, to start a fixed one from
  final String current;

  @override
  State<IpAddressDialog> createState() => _IpAddressDialogState();
}

class _IpAddressDialogState extends State<IpAddressDialog> {
  late bool _fixed = widget.config.ipMode == 'static';
  late final _address = TextEditingController(
    text: widget.config.staticIp.isEmpty && _isIpv4(widget.current)
        ? widget.current
        : widget.config.staticIp,
  );
  late final _netmask = TextEditingController(
    text: widget.config.staticNetmask,
  );
  late final _gateway = TextEditingController(
    text: widget.config.staticGateway,
  );
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _address.dispose();
    _netmask.dispose();
    _gateway.dispose();
    super.dispose();
  }

  void _save() {
    if (!_fixed) return Navigator.pop(context, {'ip_mode': 'dhcp'});
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, {
      'ip_mode': 'static',
      'static_ip': _address.text.trim(),
      'static_netmask': _netmask.text.trim(),
      'static_gateway': _gateway.text.trim(),
    });
  }

  Widget _field(String label, String hint, TextEditingController controller) =>
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextFormField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autocorrect: false,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
          validator: (v) =>
              _isIpv4(v?.trim() ?? '') ? null : 'Enter an address like $hint',
        ),
      );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('IP address'),
    contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RadioGroup<bool>(
            groupValue: _fixed,
            onChanged: (v) => setState(() => _fixed = v!),
            child: const Column(
              children: [
                RadioListTile(
                  value: false,
                  title: Text('Automatic (DHCP)'),
                  subtitle: Text('Your router gives the frame one'),
                ),
                RadioListTile(
                  value: true,
                  title: Text('Static'),
                  subtitle: Text('Always the same address'),
                ),
              ],
            ),
          ),
          if (_fixed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Form(
                key: _form,
                child: Column(
                  children: [
                    _field('Address', '192.168.1.50', _address),
                    _field('Netmask', '255.255.255.0', _netmask),
                    _field('Gateway', '192.168.1.1', _gateway),
                    const SizedBox(height: 12),
                    Text(
                      'Used from the next time the frame joins your WiFi. '
                      'With a wrong gateway it may not be reached any more.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}
