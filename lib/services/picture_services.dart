import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/server.dart';

/// The services that make a picture of a description, by the name the
/// PhotoFrame server and the frame's settings have for each.
const pictureMakers = {'openai': 'OpenAI', 'google': 'Gemini'};

const _nanoBanana3 = 'gemini-nano-banana-3';

/// The models of each service, the usual one first (the frame's web UI and
/// the server have the same).
const pictureModels = {
  'openai': {
    'gpt-image-2.6-flare': 'GPT Image 2.6 Flare (fast)',
    'gpt-image-2.6-sunburst': 'GPT Image 2.6 Sunburst (detail)',
    'gpt-image-2.5-flare': 'GPT Image 2.5 Flare',
  },
  'google': {
    _nanoBanana3: 'Nano Banana 3',
    'gemini-nano-banana-2.1': 'Nano Banana 2.1',
    'gemini-3.1-flash-lite-image': 'Gemini 3.1 Flash Lite Image',
    'gemini-3-pro-image': 'Gemini 3 Pro Image',
  },
};

/// [prompt] with a service the server has a key for, one of [makers], if any.
FramePrompt usablePrompt(FramePrompt prompt, Set<String> makers) {
  final maker = makers.contains(prompt.maker)
      ? prompt.maker
      : pictureMakers.keys.where(makers.contains).firstOrNull;
  if (maker == null) return prompt;
  return (
    maker: maker,
    model: maker == prompt.maker && prompt.model.isNotEmpty
        ? prompt.model
        : pictureModels[maker]!.keys.first,
    text: prompt.text,
  );
}

// Gemini models that take imageConfig.imageSize (1K/2K/4K)
const _geminiImageSizeModels = {
  _nanoBanana3,
  'gemini-nano-banana-2.1',
  'gemini-3.1-flash-image',
  'gemini-3-pro-image',
};

/// What to make a picture of, and with what.
typedef PictureRequest = ({
  String maker,
  String model,
  String prompt,
  bool portrait,
});

/// What the last picture was asked for with, to start the next from.
abstract final class LastPictureRequest {
  static const _key = 'last_picture_request';

  static Future<PictureRequest?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return switch (jsonDecode(prefs.getString(_key) ?? 'null')) {
        {
          'maker': final String maker,
          'model': final String model,
          'prompt': final String prompt,
          'portrait': final bool portrait,
        } =>
          (maker: maker, model: model, prompt: prompt, portrait: portrait),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(PictureRequest request) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'maker': request.maker,
        'model': request.model,
        'prompt': request.prompt,
        'portrait': request.portrait,
      }),
    );
  }
}

/// Has the service itself make a picture, with the owner's [key]. [longSide]
/// is that of the panel it is for.
Future<Uint8List> makePicture(
  http.Client client,
  PictureRequest request, {
  required String key,
  required int longSide,
}) => request.maker == 'openai'
    ? _openAi(client, request, key)
    : _gemini(client, request, key, longSide);

Future<Uint8List> _openAi(
  http.Client client,
  PictureRequest request,
  String key,
) async {
  final response = await client.post(
    Uri.parse('https://api.openai.com/v1/images/generations'),
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $key',
    },
    body: jsonEncode({
      'model': request.model,
      'prompt': request.prompt,
      'n': 1,
      'size': request.portrait ? '1024x1536' : '1536x1024',
      // Medium: the picture is dithered down to the panel's few colours,
      // where high mostly adds cost
      'quality': 'medium',
    }),
  );
  if (response.statusCode != 200) {
    throw Exception(
      'OpenAI API error: ${response.statusCode} - ${_said(response)}',
    );
  }
  final data = jsonDecode(response.body);
  final image = (data['data'] as List?)?.firstOrNull as Map?;
  if (image?['b64_json'] case final String b64) return base64Decode(b64);
  if (image?['url'] case final String url) {
    final picture = await client.get(Uri.parse(url));
    if (picture.statusCode == 200) return picture.bodyBytes;
  }
  throw Exception('No image data in response');
}

Future<Uint8List> _gemini(
  http.Client client,
  PictureRequest request,
  String key,
  int longSide,
) async {
  final response = await client.post(
    Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/'
      '${request.model}:generateContent',
    ),
    // In a header, not the URL, where it would end up in logs and errors
    headers: {'Content-Type': 'application/json', 'x-goog-api-key': key},
    body: jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': request.prompt},
          ],
        },
      ],
      'generationConfig': {
        'responseModalities': ['IMAGE'],
        'imageConfig': {
          'aspectRatio': request.portrait ? '3:4' : '4:3',
          // It may leave parts transparent otherwise; others refuse the field
          if (request.model == _nanoBanana3) 'background': 'OPAQUE',
          if (_geminiImageSizeModels.contains(request.model))
            'imageSize': longSide > 2048
                ? '4K'
                : longSide > 1024
                ? '2K'
                : '1K',
        },
      },
    }),
  );
  if (response.statusCode != 200) {
    throw Exception(
      'Gemini API error: ${response.statusCode} - ${_said(response)}',
    );
  }
  // The image is not necessarily the first part: text or thought parts can
  // come before it
  final data = jsonDecode(response.body);
  final candidate = (data['candidates'] as List?)?.firstOrNull as Map?;
  final parts = (candidate?['content']?['parts'] as List?) ?? const [];
  final b64 = parts
      .map((p) => (p as Map?)?['inlineData']?['data'])
      .firstWhere((d) => d is String && d.isNotEmpty, orElse: () => null);
  if (b64 == null) throw Exception('No image data in Gemini response');
  return base64Decode(b64 as String);
}

/// What the service said went wrong, without the JSON around it.
String _said(http.Response response) {
  try {
    final message = jsonDecode(response.body)['error']['message'];
    if (message is String && message.isNotEmpty) return message;
  } catch (_) {
    // Not in the usual form
  }
  return response.body;
}

/// The owner's API keys kept on this phone, for making pictures without a
/// frame or a server that has one.
abstract final class PictureKeys {
  static const _storage = FlutterSecureStorage();
  static String _name(String maker) => 'picture_key:$maker';

  /// By service, those there are.
  static Future<Map<String, String>> load() async {
    final keys = <String, String>{};
    for (final maker in pictureMakers.keys) {
      final key = await _storage.read(key: _name(maker)) ?? '';
      if (key.isNotEmpty) keys[maker] = key;
    }
    return keys;
  }

  /// Replaces them all: a service without one loses it.
  static Future<void> save(Map<String, String> keys) async {
    for (final maker in pictureMakers.keys) {
      final key = keys[maker]?.trim() ?? '';
      key.isEmpty
          ? await _storage.delete(key: _name(maker))
          : await _storage.write(key: _name(maker), value: key);
    }
  }
}
