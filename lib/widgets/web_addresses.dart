import 'package:flutter/material.dart';

import '../models/server.dart';

/// Of a server without [ServerFrame.addresses]
const oldServerAddresses =
    'To set the addresses here, update your PhotoFrame server.';

/// The web addresses of the pictures a frame or schedule shows, one on each
/// line.
class WebAddressesField extends StatelessWidget {
  const WebAddressesField({
    super.key,
    required this.text,
    required this.onChanged,
  });

  final String text;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => TextFormField(
    initialValue: text,
    minLines: 3,
    maxLines: 6,
    autocorrect: false,
    keyboardType: TextInputType.multiline,
    decoration: InputDecoration(
      labelText: 'Addresses',
      hintText: 'https://example.com/picture.jpg',
      helperText:
          'One on each line. With several, one of them is picked at random '
          'each time.',
      helperMaxLines: 3,
      errorText: text.trim().isEmpty ? null : addressProblem(text),
      errorMaxLines: 2,
      border: const OutlineInputBorder(),
      alignLabelWithHint: true,
    ),
    onChanged: onChanged,
  );
}

/// Asks for the [addresses] of a schedule. Pops with them, or with nothing.
class WebAddressesDialog extends StatefulWidget {
  const WebAddressesDialog({super.key, required this.addresses});

  final List<String> addresses;

  @override
  State<WebAddressesDialog> createState() => _WebAddressesDialogState();
}

class _WebAddressesDialogState extends State<WebAddressesDialog> {
  late var _text = widget.addresses.join('\n');

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Web addresses'),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: WebAddressesField(
        text: _text,
        onChanged: (text) => setState(() => _text = text),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: addressProblem(_text) == null
            ? () => Navigator.pop(context, addressesIn(_text))
            : null,
        child: const Text('Save'),
      ),
    ],
  );
}
