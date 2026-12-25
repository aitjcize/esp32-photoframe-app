import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';

/// AI image generation screen.
/// Supports OpenAI (GPT Image, DALL-E) and Google Gemini.
class AiGenerationScreen extends StatefulWidget {
  const AiGenerationScreen({super.key});

  @override
  State<AiGenerationScreen> createState() => _AiGenerationScreenState();
}

class _AiGenerationScreenState extends State<AiGenerationScreen> {
  final _client = http.Client();
  final _closed = Completer<Uint8List>()..future.ignore();

  final _promptController = TextEditingController();
  int _provider = 0; // 0 = OpenAI, 1 = Google Gemini
  String _model = 'gpt-image-2.6-flare';
  bool _generating = false;
  Uint8List? _generatedImage;

  String? _openaiKey;
  String? _googleKey;

  final _openaiModels = const [
    {'title': 'GPT Image 2.6 Flare (fast)', 'value': 'gpt-image-2.6-flare'},
    {
      'title': 'GPT Image 2.6 Sunburst (detail)',
      'value': 'gpt-image-2.6-sunburst',
    },
    {'title': 'GPT Image 2.5 Flare', 'value': 'gpt-image-2.5-flare'},
  ];

  // Gemini models that take imageConfig.imageSize (1K/2K/4K)
  static const _geminiImageSizeModels = {
    'gemini-nano-banana-2.1',
    'gemini-3.1-flash-image',
    'gemini-3-pro-image',
  };

  final _geminiModels = const [
    {'title': 'Nano Banana 2.1', 'value': 'gemini-nano-banana-2.1'},
    {
      'title': 'Gemini 3.1 Flash Lite Image (budget)',
      'value': 'gemini-3.1-flash-lite-image',
    },
    {'title': 'Gemini 3 Pro Image', 'value': 'gemini-3-pro-image'},
  ];

  @override
  void initState() {
    super.initState();
    final config = context.read<DeviceProvider>().config;
    _openaiKey = config?.openaiApiKey;
    _googleKey = config?.googleApiKey;

    // Default to whichever key is available
    if (_openaiKey != null && _openaiKey!.isNotEmpty) {
      _provider = 0;
      _model = 'gpt-image-2.6-flare';
    } else if (_googleKey != null && _googleKey!.isNotEmpty) {
      _provider = 1;
      _model = 'gemini-nano-banana-2.1';
    }
  }

  @override
  void dispose() {
    _promptController.dispose();
    // A generation still running ends here, so the app returns to a hotspot
    // frame's network now rather than whenever the service answers
    _closed.completeError(StateError('closed'));
    _client.close();
    super.dispose();
  }

  bool get _hasApiKeys =>
      (_openaiKey != null && _openaiKey!.isNotEmpty) ||
      (_googleKey != null && _googleKey!.isNotEmpty);

  List<Map<String, String>> get _currentModels =>
      _provider == 0 ? _openaiModels : _geminiModels;

  Future<void> _generate() async {
    final prompt = _promptController.text.trim();
    if (prompt.isEmpty) return;

    setState(() {
      _generating = true;
      _generatedImage = null;
    });

    try {
      final provider = context.read<DeviceProvider>();
      final config = provider.config;
      final isPortrait = config?.displayOrientation == 'portrait';
      final apiKey = _provider == 0 ? _openaiKey! : _googleKey!;

      Uint8List imageBytes;

      // Over the internet, not a hotspot frame's network
      imageBytes = await provider.wifiBinding.overInternet(
        () => Future.any([
          _provider == 0
              ? _generateOpenAI(apiKey, prompt, isPortrait)
              : _generateGemini(apiKey, prompt, isPortrait),
          _closed.future,
        ]),
      );

      if (mounted) {
        setState(() => _generatedImage = imageBytes);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Generation failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<Uint8List> _generateOpenAI(
    String apiKey,
    String prompt,
    bool isPortrait,
  ) async {
    final body = <String, dynamic>{
      'model': _model,
      'prompt': prompt,
      'n': 1,
      'size': isPortrait ? '1024x1536' : '1536x1024',
      // Medium: the picture is dithered down to the panel's few colours,
      // where high mostly adds cost
      'quality': 'medium',
    };

    final response = await _client.post(
      Uri.parse('https://api.openai.com/v1/images/generations'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $apiKey',
      },
      body: jsonEncode(body),
    );

    if (response.statusCode != 200) {
      throw Exception(
        'OpenAI API error: ${response.statusCode} - ${response.body}',
      );
    }

    final data = jsonDecode(response.body);
    final image = (data['data'] as List?)?.firstOrNull as Map?;
    final b64 = image?['b64_json'] as String?;
    if (b64 != null) {
      return base64Decode(b64);
    }

    final url = image?['url'] as String?;
    if (url != null) {
      final imgResponse = await _client.get(Uri.parse(url));
      if (imgResponse.statusCode == 200) return imgResponse.bodyBytes;
    }

    throw Exception('No image data in response');
  }

  Future<Uint8List> _generateGemini(
    String apiKey,
    String prompt,
    bool isPortrait,
  ) async {
    final provider = context.read<DeviceProvider>();
    final sysInfo = provider.systemInfo;
    final maxDim = math.max(
      sysInfo?.displayWidth ?? 800,
      sysInfo?.displayHeight ?? 480,
    );

    final imageConfig = <String, dynamic>{
      'aspectRatio': isPortrait ? '3:4' : '4:3',
    };

    if (_geminiImageSizeModels.contains(_model)) {
      if (maxDim > 2048) {
        imageConfig['imageSize'] = '4K';
      } else if (maxDim > 1024) {
        imageConfig['imageSize'] = '2K';
      } else {
        imageConfig['imageSize'] = '1K';
      }
    }

    final response = await _client.post(
      Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$_model:generateContent',
      ),
      // In a header, not the URL, where it would end up in logs and errors
      headers: {'Content-Type': 'application/json', 'x-goog-api-key': apiKey},
      body: jsonEncode({
        'contents': [
          {
            'parts': [
              {'text': prompt},
            ],
          },
        ],
        'generationConfig': {
          'responseModalities': ['Image'],
          'imageConfig': imageConfig,
        },
      }),
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Gemini API error: ${response.statusCode} - ${response.body}',
      );
    }

    // The image is not necessarily the first part: text or thought parts can
    // come before it
    final data = jsonDecode(response.body);
    final candidate = (data['candidates'] as List?)?.firstOrNull as Map?;
    final parts = (candidate?['content']?['parts'] as List?) ?? const [];
    final b64 =
        parts
                .map((p) => (p as Map?)?['inlineData']?['data'])
                .firstWhere(
                  (d) => d is String && d.isNotEmpty,
                  orElse: () => null,
                )
            as String?;
    if (b64 == null) {
      throw Exception('No image data in Gemini response');
    }
    return base64Decode(b64);
  }

  void _useImage() {
    if (_generatedImage == null) return;
    // Return the generated image bytes to the caller
    Navigator.pop(context, _generatedImage);
  }

  Future<void> _saveToGallery() async {
    if (_generatedImage == null) return;
    try {
      await ImageGallerySaverPlus.saveImage(
        _generatedImage!,
        quality: 95,
        name: 'ai-generated-${DateTime.now().millisecondsSinceEpoch}',
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Saved to photo album')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Create a picture')),
      body: !_hasApiKeys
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
                      "frame's settings, under AI image generation.",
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
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Provider selector
                if ((_openaiKey?.isNotEmpty ?? false) &&
                    (_googleKey?.isNotEmpty ?? false))
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('OpenAI')),
                      ButtonSegment(value: 1, label: Text('Gemini')),
                    ],
                    selected: {_provider},
                    onSelectionChanged: (v) {
                      setState(() {
                        _provider = v.first;
                        _model = _currentModels.first['value']!;
                      });
                    },
                  ),
                const SizedBox(height: 12),

                // Model selector
                DropdownButtonFormField<String>(
                  value: _model,
                  decoration: const InputDecoration(
                    labelText: 'Model',
                    border: OutlineInputBorder(),
                  ),
                  items: _currentModels
                      .map(
                        (m) => DropdownMenuItem(
                          value: m['value'],
                          child: Text(m['title']!),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _model = v);
                  },
                ),
                const SizedBox(height: 12),

                // Prompt
                TextField(
                  controller: _promptController,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'What should it show?',
                    hintText: 'A lighthouse at dusk, painted in oil',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 12),

                // Generate button
                FilledButton.icon(
                  onPressed: _generating ? null : _generate,
                  icon: _generating
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.auto_awesome),
                  label: Text(_generating ? 'Creating…' : 'Create'),
                ),
                const SizedBox(height: 16),

                // Generated image preview
                if (_generatedImage != null) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(_generatedImage!, fit: BoxFit.contain),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _useImage,
                          icon: const Icon(Icons.check),
                          label: const Text('Use this picture'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: _saveToGallery,
                        icon: const Icon(Icons.save_alt),
                        tooltip: 'Save to photo album',
                      ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }
}
