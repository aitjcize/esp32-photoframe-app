import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/ai_generation_screen.dart';
import 'package:esp32_photoframe_app/services/picture_services.dart';
import 'package:esp32_photoframe_app/widgets/picture_form.dart';
import 'package:esp32_photoframe_app/widgets/prompt_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

/// Stands in for the OpenAI and Gemini image APIs: nothing leaves the test.
class FakeImageApis {
  final List<http.Request> requests = [];

  /// The reply to the next generation request, by host.
  http.Response Function(http.Request)? openai;
  http.Response Function(http.Request)? gemini;

  /// Holds every request until it completes, when set
  Completer<http.Response>? pending;

  http.Client get client => MockClient((r) async {
    requests.add(r);
    if (pending != null) return pending!.future;
    switch (r.url.host) {
      case 'api.openai.com':
        return openai!(r);
      case 'generativelanguage.googleapis.com':
        return gemini!(r);
      case 'cdn.example.com':
        return http.Response.bytes(tinyPng, 200);
    }
    return http.Response('unexpected host ${r.url.host}', 599);
  });

  Map<String, dynamic> body(int i) =>
      jsonDecode(requests[i].body) as Map<String, dynamic>;
}

http.Response openaiImage(_) => http.Response(
  jsonEncode({
    'data': [
      {'b64_json': base64Encode(tinyPng)},
    ],
  }),
  200,
);

http.Response geminiImage(_) => http.Response(
  jsonEncode({
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': 'Here is your picture'},
            {
              'inlineData': {'mimeType': 'image/png', 'data': ''},
            },
            {
              'inlineData': {
                'mimeType': 'image/png',
                'data': base64Encode(tinyPng),
              },
            },
          ],
        },
      },
    ],
  }),
  200,
);

void main() {
  late FakeFrame frame;
  late FakeImageApis apis;
  late List<Uint8List?> results;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
    apis = FakeImageApis()
      ..openai = openaiImage
      ..gemini = geminiImage;
    results = [];
  });

  /// Opens the screen over a frame with [openai] and [google] keys, running
  /// [body] with every top-level http call going to [apis].
  Future<void> withScreen(
    WidgetTester tester,
    Future<void> Function(DeviceProvider provider) body, {
    String openai = '',
    String google = '',
    Device device = frameDevice,
    List<bool>? wifiBindings,
  }) async {
    frame.config['openai_api_key'] = openai;
    frame.config['google_api_key'] = google;
    final provider = await connectedProvider(
      frame,
      device: device,
      wifiBindings: wifiBindings,
    );
    await http.runWithClient(() async {
      await pumpPushed<Uint8List>(
        tester,
        provider,
        const AiGenerationScreen(),
        results,
        // Wide enough for the longest model name in the test font, whose
        // glyphs are all em-square.
        size: const Size(1000, 1000),
      );
      await body(provider);
    }, () => apis.client);
  }

  Future<void> generate(WidgetTester tester, String prompt) async {
    await tester.enterText(find.widgetWithText(TextField, 'Prompt'), prompt);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
  }

  testWidgets('without API keys it says where to add them', (tester) async {
    await withScreen(tester, (_) async {
      expect(
        find.textContaining('needs an OpenAI or Google Gemini API key'),
        findsOneWidget,
      );
      await tester.tap(find.text('Go back'));
      await tester.pumpAndSettle();
      expect(results, [null]);
    });
  });

  testWidgets('a hotspot frame connected, generation still goes out over '
      'the internet (esp32-photoframe #90)', (tester) async {
    final bindings = <bool>[];
    final during = <bool>[];
    apis.openai = (r) {
      during.add(bindings.last);
      return openaiImage(r);
    };
    await withScreen(
      tester,
      openai: 'sk-test',
      device: const Device(name: 'Booth', host: kHotspotHost),
      wifiBindings: bindings,
      (_) async {
        await generate(tester, 'a lighthouse');
        expect(during, [false]); // unbound while asking OpenAI
        expect(bindings.last, isTrue); // the frame's network again
      },
    );
  });

  testWidgets('leaving mid-generation puts the app back on the hotspot '
      'frame\'s network', (tester) async {
    final bindings = <bool>[];
    final answer = Completer<http.Response>();
    await withScreen(
      tester,
      openai: 'sk-test',
      device: const Device(name: 'Booth', host: kHotspotHost),
      wifiBindings: bindings,
      (_) async {
        apis.pending = answer;
        await tester.enterText(
          find.widgetWithText(TextField, 'Prompt'),
          'a lighthouse',
        );
        await tester.tap(find.text('Create'));
        await tester.pump();
        expect(bindings.last, isFalse); // away on the internet
        Navigator.of(tester.element(find.byType(AiGenerationScreen))).pop();
        await tester.pumpAndSettle();
        expect(bindings.last, isTrue); // without waiting for OpenAI
      },
    );
  });

  testWidgets('OpenAI: a prompt becomes an image to edit and display', (
    tester,
  ) async {
    await withScreen(tester, openai: 'sk-test', (_) async {
      expect(find.text('OpenAI'), findsNothing); // one provider, no switch
      expect(find.text('GPT Image 2.6 Flare (fast)'), findsOneWidget);
      await generate(tester, '  a lighthouse at dusk ');
      final request = apis.requests.single;
      expect(
        request.url.toString(),
        'https://api.openai.com/v1/images/generations',
      );
      expect(request.headers['authorization'], 'Bearer sk-test');
      expect(apis.body(0), {
        'model': 'gpt-image-2.6-flare',
        'prompt': 'a lighthouse at dusk',
        'n': 1,
        'size': '1536x1024',
        'quality': 'medium',
      });
      await tester.tap(find.text('Use this picture'));
      await tester.pumpAndSettle();
      expect(results.single, tinyPng);
    });
  });

  testWidgets('an example is a prompt like any other', (tester) async {
    await withScreen(tester, openai: 'sk-test', (_) async {
      await tester.tap(find.text('Woodblock print'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(apis.body(0)['prompt'], examplePrompts['Woodblock print']);
    });
  });

  testWidgets('an example taken is still there after scrolling past it', (
    tester,
  ) async {
    await withScreen(tester, openai: 'sk-test', (_) async {
      await generate(tester, 'a lighthouse');
      // Far enough below the prompt for the list to let go of it
      tester.view.physicalSize = const Size(1000, 100);
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      final chip = find.text('Woodblock print');
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      final list = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(PictureForm),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      list.jumpTo(list.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.byType(TextField, skipOffstage: false), findsNothing);
      list.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text(examplePrompts['Woodblock print']!), findsOneWidget);
    });
  });

  testWidgets('the last picture stays while the next is made, and if that '
      'fails', (tester) async {
    await withScreen(tester, openai: 'sk-test', (_) async {
      await generate(tester, 'a fox');
      final use = find.text('Use this picture');
      expect(use, findsOneWidget);
      apis.pending = Completer();
      await tester.ensureVisible(find.text('Create'));
      await tester.tap(find.text('Create'));
      await tester.pump();
      expect(find.text('Creating…'), findsOneWidget);
      expect(use, findsOneWidget);
      apis.pending!.complete(http.Response('{"error":"quota"}', 429));
      await tester.pumpAndSettle();
      expect(find.textContaining('Generation failed'), findsOneWidget);
      await tester.tap(use);
      await tester.pumpAndSettle();
      expect(results.single, tinyPng);
    });
  });

  testWidgets('it starts with what was used last', (tester) async {
    Future<void> open(Future<void> Function(DeviceProvider) body) =>
        withScreen(tester, openai: 'sk', google: 'g', body);
    await open((_) async {
      await tester.tap(find.text('Gemini'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nano Banana 3'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nano Banana 2.1').last);
      await tester.pumpAndSettle();
      await generate(tester, 'a fox');
    });
    await tester.pumpWidget(const SizedBox());
    await open((_) async {
      expect(find.text('a fox'), findsOneWidget);
      expect(find.text('Nano Banana 2.1'), findsOneWidget);
    });
    await tester.pumpWidget(const SizedBox());
    // Without the key it had
    await withScreen(tester, openai: 'sk', (_) async {
      expect(find.text('a fox'), findsOneWidget);
      expect(find.text('GPT Image 2.6 Flare (fast)'), findsOneWidget);
    });
  });

  testWidgets('a model no longer offered gives way to the usual one', (
    tester,
  ) async {
    await LastPictureRequest.save((
      maker: 'google',
      model: 'gone',
      prompt: 'a fox',
      portrait: false,
    ));
    await withScreen(tester, openai: 'sk', google: 'g', (_) async {
      expect(find.text('Nano Banana 3'), findsOneWidget);
    });
  });

  testWidgets('a frame without colors asks for none', (tester) async {
    frame.systemInfo['display_type'] = 'gc4';
    await withScreen(tester, openai: 'sk-test', (_) async {
      await generate(tester, 'a fox');
      expect(
        apis.body(0)['prompt'],
        'a fox Black and white, grayscale, high tonal contrast.',
      );
    });
  });

  testWidgets('an empty prompt sends nothing', (tester) async {
    await withScreen(tester, openai: 'sk-test', (_) async {
      await generate(tester, '   ');
      expect(apis.requests, isEmpty);
      expect(find.text('Use this picture'), findsNothing);
    });
  });

  testWidgets('a portrait frame asks for a portrait image', (tester) async {
    frame.config['display_orientation'] = 'portrait';
    await withScreen(tester, openai: 'sk-test', (_) async {
      await tester.tap(find.text('GPT Image 2.6 Flare (fast)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GPT Image 2.5 Flare').last);
      await tester.pumpAndSettle();
      await generate(tester, 'cat');
      expect(apis.body(0)['size'], '1024x1536');
      expect(apis.body(0)['model'], 'gpt-image-2.5-flare');
    });
  });

  testWidgets('an image given as a URL is downloaded', (tester) async {
    apis.openai = (_) => http.Response(
      jsonEncode({
        'data': [
          {'url': 'https://cdn.example.com/x.png'},
        ],
      }),
      200,
    );
    await withScreen(tester, openai: 'sk-test', (_) async {
      await generate(tester, 'cat');
      expect(apis.requests.last.url.host, 'cdn.example.com');
      expect(find.text('Use this picture'), findsOneWidget);
    });
  });

  for (final (name, reply, message) in [
    (
      'an API error',
      http.Response('{"error":"quota"}', 429),
      'OpenAI API error: 429',
    ),
    (
      'what the service says',
      http.Response('{"error":{"message":"Out of credits."}}', 429),
      'OpenAI API error: 429 - Out of credits.',
    ),
    (
      'a reply without an image',
      http.Response('{"data":[{}]}', 200),
      'No image data in response',
    ),
    (
      'a reply with no images',
      http.Response('{"data":[]}', 200),
      'No image data in response',
    ),
  ]) {
    testWidgets('OpenAI: $name is reported', (tester) async {
      apis.openai = (_) => reply;
      await withScreen(tester, openai: 'sk-test', (_) async {
        await generate(tester, 'cat');
        expect(find.textContaining('Generation failed'), findsOneWidget);
        expect(find.textContaining(message), findsOneWidget);
        expect(find.text('Use this picture'), findsNothing);
        // The button is usable again.
        expect(find.text('Create'), findsOneWidget);
      });
    });
  }

  testWidgets('Gemini: the key goes in a header and the image is found '
      'among the parts', (tester) async {
    await withScreen(tester, google: 'g-key', (_) async {
      expect(find.text('Nano Banana 3'), findsOneWidget);
      await generate(tester, 'mountains');
      final request = apis.requests.single;
      expect(
        request.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/'
        'gemini-nano-banana-3:generateContent',
      );
      expect(request.url.query, isEmpty);
      expect(request.headers['x-goog-api-key'], 'g-key');
      final body = apis.body(0);
      expect(body['contents'][0]['parts'][0]['text'], 'mountains');
      expect(body['generationConfig']['imageConfig'], {
        'aspectRatio': '4:3',
        'background': 'OPAQUE',
        'imageSize': '1K',
      });
      expect(find.text('Use this picture'), findsOneWidget);
    });
  });

  for (final (width, size) in [(1600, '2K'), (3000, '4K')]) {
    testWidgets('Gemini: a $width px panel asks for $size', (tester) async {
      frame.systemInfo['width'] = width;
      frame.config['display_orientation'] = 'portrait';
      await withScreen(tester, google: 'g-key', (_) async {
        await generate(tester, 'x');
        expect(apis.body(0)['generationConfig']['imageConfig'], {
          'aspectRatio': '3:4',
          'background': 'OPAQUE',
          'imageSize': size,
        });
      });
    });
  }

  testWidgets('Gemini: a model without sizes gets no imageSize', (
    tester,
  ) async {
    await withScreen(tester, google: 'g-key', (_) async {
      await tester.tap(find.text('Nano Banana 3'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gemini 3.1 Flash Lite Image').last);
      await tester.pumpAndSettle();
      await generate(tester, 'x');
      expect(apis.body(0)['generationConfig']['imageConfig'], {
        'aspectRatio': '4:3',
      });
    });
  });

  for (final (name, reply, message) in [
    ('an API error', http.Response('bad', 400), 'Gemini API error: 400'),
    (
      'a reply without an image',
      http.Response(
        '{"candidates":[{"content":{"parts":[{"text":"refused"}]}}]}',
        200,
      ),
      'No image data in Gemini response',
    ),
    (
      'a reply with no candidates',
      http.Response('{"candidates":[]}', 200),
      'No image data in Gemini response',
    ),
  ]) {
    testWidgets('Gemini: $name is reported', (tester) async {
      apis.gemini = (_) => reply;
      await withScreen(tester, google: 'g-key', (_) async {
        await generate(tester, 'x');
        expect(find.textContaining(message), findsOneWidget);
      });
    });
  }

  testWidgets('with both keys the provider can be switched', (tester) async {
    await withScreen(tester, openai: 'sk', google: 'g', (_) async {
      expect(find.text('GPT Image 2.6 Flare (fast)'), findsOneWidget);
      await tester.tap(find.text('Gemini'));
      await tester.pumpAndSettle();
      expect(find.text('Nano Banana 3'), findsOneWidget);
      await generate(tester, 'x');
      expect(
        apis.requests.single.url.host,
        'generativelanguage.googleapis.com',
      );
    });
  });

  group('saving to the photo album', () {
    late List<MethodCall> calls;

    void mockSaver(WidgetTester tester, {bool fail = false}) {
      calls = [];
      const channel = MethodChannel('image_gallery_saver_plus');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        if (fail) throw PlatformException(code: 'denied');
        return {'isSuccess': true};
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
    }

    testWidgets('saves the generated bytes', (tester) async {
      mockSaver(tester);
      await withScreen(tester, openai: 'sk', (_) async {
        await generate(tester, 'x');
        await tester.tap(find.byTooltip('Save to photo album'));
        await tester.pumpAndSettle();
        expect(calls.single.method, 'saveImageToGallery');
        expect((calls.single.arguments as Map)['imageBytes'], tinyPng);
        expect(find.text('Saved to photo album'), findsOneWidget);
      });
    });

    testWidgets('a refusal is reported', (tester) async {
      mockSaver(tester, fail: true);
      await withScreen(tester, openai: 'sk', (_) async {
        await generate(tester, 'x');
        await tester.tap(find.byTooltip('Save to photo album'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Failed to save'), findsOneWidget);
      });
    });
  });
}
