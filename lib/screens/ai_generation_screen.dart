import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import '../services/picture_services.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/picture_form.dart';

/// Makes a picture for the connected frame, with the API keys in its
/// settings. Pops with the picture.
class AiGenerationScreen extends StatefulWidget {
  const AiGenerationScreen({super.key});

  @override
  State<AiGenerationScreen> createState() => _AiGenerationScreenState();
}

class _AiGenerationScreenState extends State<AiGenerationScreen> {
  final _client = http.Client();
  final _closed = Completer<Uint8List>()..future.ignore();
  late final Map<String, String> _keys;

  @override
  void initState() {
    super.initState();
    final config = context.read<DeviceProvider>().config;
    _keys = {
      if (config != null && config.openaiApiKey.isNotEmpty)
        'openai': config.openaiApiKey,
      if (config != null && config.googleApiKey.isNotEmpty)
        'google': config.googleApiKey,
    };
  }

  @override
  void dispose() {
    // A generation still running ends here, so the app returns to a hotspot
    // frame's network now rather than whenever the service answers
    _closed.completeError(StateError('closed'));
    _client.close();
    super.dispose();
  }

  Future<Uint8List> _make(PictureRequest request) {
    final provider = context.read<DeviceProvider>();
    final info = provider.systemInfo;
    // Over the internet, not a hotspot frame's network
    return provider.wifiBinding.overInternet(
      () => Future.any([
        makePicture(
          _client,
          request,
          key: _keys[request.maker]!,
          longSide: math.max(
            info?.displayWidth ?? 800,
            info?.displayHeight ?? 480,
          ),
        ),
        _closed.future,
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: const Text('Create a picture')),
    body: _keys.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.key_off, size: 48),
                  const SizedBox(height: 16),
                  const Text(
                    'This needs an OpenAI or Google Gemini API key. Add one in the '
                    "frame's settings, under AI generation.",
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Go back'),
                  ),
                ],
              ),
            ),
          )
        : PictureForm(
            makers: _keys.keys.toSet(),
            portrait:
                context.read<DeviceProvider>().config?.displayOrientation ==
                'portrait',
            grayscale: context.read<DeviceProvider>().panel.grayscale,
            make: _make,
            actions: (picture) => FilledButton.icon(
              onPressed: () => Navigator.pop(context, picture),
              icon: const Icon(Icons.check),
              label: const Text('Use this picture'),
            ),
          ),
  );
}
