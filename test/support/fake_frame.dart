import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/services/frame_http_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

/// A file the app sent in a multipart request.
class UploadedPart {
  const UploadedPart(this.field, this.filename, this.bytes);

  final String field;
  final String filename;
  final Uint8List bytes;
}

/// What the frame received for one display or upload request.
class Upload {
  const Upload(this.album, this.parts);

  /// Null for /api/display-image, which shows the image without storing it.
  final String? album;
  final List<UploadedPart> parts;

  UploadedPart part(String field) => parts.firstWhere((p) => p.field == field);
}

/// What a frame with a built-in wake radio adds to its system info.
const fakeRadioMac = 'AA:BB:CC:DD:EE:FF';
const fakeRadioInfo = {
  'device_id': '0011220dafc8',
  'bt_wake': {'mode': 'pulse', 'mac': fakeRadioMac, 'name': 'Frame DAFC8'},
};

/// A small 2x2 PNG, served for every /api/image request.
final Uint8List tinyPng = Uint8List.fromList(
  img.encodePng(img.Image(width: 2, height: 2)..clear(img.ColorRgb8(9, 9, 9))),
);

/// An in-memory stand-in for the firmware's HTTP API: enough state for the
/// app's screens to read and change (config, albums, images, OTA), with
/// switches for the failures they have to cope with. Used through
/// [client] in unit and widget tests and through [serveFakeFrame] over a
/// real socket in the integration tests.
class FakeFrame {
  FakeFrame({
    this.password = '',
    String deviceName = 'Study',
    String displayType = 'spectra6',
    int width = 800,
    int height = 480,
    Map<String, dynamic>? config,
    Map<String, List<String>>? albums,
  }) : systemInfo = {
         'device_name': deviceName,
         'device_id': 'aa:bb:cc',
         'version': 'v2.21.0',
         'board_name': 'reTerminal E1002',
         'width': width,
         'height': height,
         'has_sdcard': true,
         'sdcard_inserted': true,
         'has_flash_storage': false,
         'storage_total': 4096 * 1024,
         'storage_used': 1024 * 1024,
         'display_type': displayType,
       },
       config = {
         'device_name': deviceName,
         'wifi_ssid': 'HomeNet',
         'display_orientation': 'landscape',
         'display_rotation_deg': 0,
         'timezone': 'UTC0',
         'ntp_server': 'pool.ntp.org',
         'auto_rotate': true,
         'rotate_cron': ['0 */12 *'],
         'rotation_mode': 'storage',
         'sd_rotation_mode': 'sequential',
         'image_url': '',
         'save_downloaded_images': false,
         'access_token': '',
         'http_header_key': '',
         'http_header_value': '',
         'sleep_schedule_enabled': false,
         'sleep_schedule_start': 0,
         'sleep_schedule_end': 0,
         'deep_sleep_enabled': true,
         'ha_url': '',
         'openai_api_key': '',
         'google_api_key': '',
         'http_auth_enabled': password.isNotEmpty,
         ...?config,
       },
       albums = {
         for (final e
             in (albums ??
                     {
                       'Default': ['a.epdgz', 'b.epdgz'],
                       'Trips': ['c.epdgz'],
                     })
                 .entries)
           e.key: [...e.value],
       } {
    albumEnabled.addAll({for (final a in this.albums.keys) a: true});
  }

  /// The frame's own HTTP password; empty means the API is open.
  String password;

  /// What GET /api/wifi/scan reports
  List<Map<String, dynamic>> networks = [
    {'ssid': 'HomeNet', 'rssi': -48, 'auth': 'WPA2'},
    {'ssid': 'Cafe', 'rssi': -70, 'auth': 'Open'},
  ];

  /// The networks POST /api/wifi/mode can join, with their passwords
  Map<String, String> joinable = {'HomeNet': 'hunter22', 'Cafe': ''};

  /// What GET /api/tailscale answers, and what a change makes of it
  Map<String, dynamic> tailscale = {'state': 'off', 'can_forget': false};
  Map<String, Map<String, dynamic>> tailscaleAfter = {};

  /// What GET /api/sensor answers, with nulls from a frame without a sensor
  Map<String, dynamic> sensor = {
    'temperature': 21.5,
    'humidity': 40,
    'status': 'ok',
  };

  /// What it logged, if anything
  String? debugLog;

  /// The servers with certificates of their own
  Set<String> selfSigned = {};

  /// The timestamp POST /api/time last set
  int? clockSetTo;

  final Map<String, dynamic> systemInfo;
  final Map<String, dynamic> config;

  /// Album name to image filenames, in display order.
  final Map<String, List<String>> albums;
  final Map<String, bool> albumEnabled = {};

  /// Answer for /api/battery; null makes the frame answer 404, as boards
  /// without a fuel gauge do.
  Map<String, dynamic>? battery = {
    'battery_voltage': 3900,
    'battery_level': 80,
    'charging': false,
    'usb_connected': false,
    'battery_connected': true,
  };

  /// What a color frame starts with (processing_settings.c)
  static const defaultProcessing = <String, dynamic>{
    'exposure': 1.0,
    'saturation': 1.0,
    'toneMode': 'contrast',
    'contrast': 1.0,
    'strength': 0.9,
    'shadowBoost': 0.0,
    'highlightCompress': 1.5,
    'midpoint': 0.5,
    'colorMethod': 'rgb',
    'ditherAlgorithm': 'floyd-steinberg',
    'compressDynamicRange': true,
    'scaleMode': 'cover',
    'backgroundColor': 'white',
  };
  Map<String, dynamic> processingSettings = {...defaultProcessing};
  Map<String, dynamic> paletteSettings = {};

  String currentImage = 'Default/a.epdgz';

  /// What GET /api/current_image answers, if not [pictureOf] it
  Uint8List? picture;

  /// Whether it shows one it can't tell of
  bool pictureless = false;

  /// The picture it serves while it shows [image]: a PNG that differs by it.
  static Uint8List pictureOf(String image) =>
      Uint8List.fromList([...tinyPng, ...image.codeUnits]);

  /// /api/ota/status answers, in order; the last one repeats.
  List<Map<String, dynamic>> otaStatus = [
    {'state': 'idle', 'current_version': 'v2.21.0', 'latest_version': '-'},
  ];

  /// Hold or drop a reply after the frame has already saved the selection.
  Future<void>? channelReply;

  /// Hold the reply to a request for another picture, until it is drawn
  Future<void>? drawn;
  Future<void>? installReply;

  /// Becomes [otaStatus] when the app asks the frame to check for updates.
  List<Map<String, dynamic>> otaAfterCheck = [
    {'state': 'checking', 'current_version': 'v2.21.0', 'latest_version': '-'},
    {
      'state': 'idle',
      'current_version': 'v2.21.0',
      'latest_version': 'v2.21.0',
    },
  ];

  /// Becomes [otaStatus] when the app starts an update.
  List<Map<String, dynamic>> otaAfterUpdate = [
    {
      'state': 'downloading',
      'current_version': 'v2.21.0',
      'latest_version': 'v2.22.0',
      'progress_percent': 40,
    },
    {'state': 'success', 'current_version': 'v2.21.0'},
  ];

  /// Answer these requests ("METHOD /path") with this status and an error
  /// body instead of handling them.
  final Map<String, int> failures = {};

  /// Answer these requests ("METHOD /path") with 400 and this message, as the
  /// firmware puts it
  final Map<String, String> refusals = {};

  /// Settings it leaves as they are without a word, as the firmware does with
  /// a value of the wrong type
  final Set<String> keeps = {};

  /// Requests ("METHOD /path") that arrive, but whose reply is lost
  final Set<String> lostReplies = {};

  /// While set, no request connects: the frame is asleep or gone.
  bool unreachable = false;

  /// While set, requests wait for it before they are answered, so a test
  /// can look at the app mid-request.
  Future<void>? gate;

  /// Every request, in order.
  final List<http.Request> requests = [];

  /// Every display-image and upload, in order.
  final List<Upload> uploads = [];

  /// Raw configs the app posted to /api/config (import).
  final List<Map<String, dynamic>> rawConfigs = [];

  bool asleep = false;
  bool factoryReset = false;

  /// A client whose requests this frame answers.
  http.Client get client => MockClient(handle);

  /// Requests for [path] with [method], in order.
  List<http.Request> requestsTo(String method, String path) => [
    for (final r in requests)
      if (r.method == method && r.url.path == path) r,
  ];

  /// The JSON bodies of the PATCH /api/config requests, in order.
  List<Map<String, dynamic>> get patches => [
    for (final r in requestsTo('PATCH', '/api/config'))
      jsonDecode(r.body) as Map<String, dynamic>,
  ];

  static String authHeader(String password) =>
      'Basic ${base64Encode(utf8.encode('photoframe:$password'))}';

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    await gate;
    if (unreachable) throw NotConnectedException('connection refused');
    final route = '${request.method} ${request.url.path}';
    if (lostReplies.contains(route)) {
      throw http.ClientException('connection reset');
    }
    final failure = failures[route];
    if (failure != null) {
      return http.Response('{"error":"injected failure"}', failure);
    }
    if (refusals[route] case final message?) return _refuse(message);
    if (password.isNotEmpty &&
        request.url.path != '/api/time' &&
        request.headers['authorization'] != authHeader(password)) {
      return http.Response('{"error":"authentication required"}', 401);
    }
    if (route == 'GET /api/time' && password.isNotEmpty) {
      return http.Response('{"error":"authentication required"}', 401);
    }
    final q = request.url.queryParameters;
    switch (route) {
      case 'GET /api/time':
        return _json({'time': 0});
      case 'POST /api/time':
        // Only a hotspot frame takes the client's clock (esp32-photoframe #90)
        if (config['wifi_mode'] != 'hotspot') {
          return http.Response('{"error":"not in hotspot mode"}', 409);
        }
        clockSetTo = (jsonDecode(request.body) as Map)['timestamp'] as int;
        return _json({'status': 'success'});
      case 'GET /api/wifi/scan':
        return _json(networks);
      case 'POST /api/wifi/mode':
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final mode = body['mode'];
        if (mode == config['wifi_mode']) {
          return _json({'status': 'success', 'restart': false});
        }
        if (mode == 'sta') {
          final ssid = body['ssid'] as String? ?? '';
          final typed = body['password'] as String?;
          // None typed: the saved network's, else none (wifi_mode_sta_password)
          final password =
              typed ?? (ssid == config['wifi_ssid'] ? joinable[ssid] : '');
          if (joinable[ssid] == null || joinable[ssid] != password) {
            return http.Response(
              '{"error":"Could not join that network."}',
              400,
            );
          }
          config['wifi_ssid'] = ssid;
        }
        config['wifi_mode'] = mode;
        return _json({
          'status': 'success',
          'restart': true,
          if (mode == 'hotspot') ...{
            'ssid': 'PhotoFrame - 1A2B',
            'password': 'newpassword1',
          },
        });
      case 'GET /api/system-info':
        return _json({
          // A module on a pin, as long as it is enabled
          if (config['bt_wake_enabled'] == true &&
              config['bt_wake_pins'] != null)
            'bt_wake': {
              'mode': config['bt_wake_mode'] ?? 'pulse',
              'mac': config['bt_wake_mac'] ?? '',
            },
          ...systemInfo,
        });
      case 'GET /api/tailscale':
        return _json(tailscale);
      case 'PUT /api/tailscale':
        tailscale = tailscaleAfter[jsonDecode(request.body)['action']]!;
        return _json({'restart': true});
      case 'GET /api/battery':
        final b = battery;
        return b == null ? http.Response('not found', 404) : _json(b);
      case 'GET /api/sensor':
        return _json(sensor);
      case 'POST /api/panel':
        final id = jsonDecode(request.body)['panel'];
        final restart = systemInfo['panel'] != id;
        systemInfo['panel'] = id;
        return _json({'status': 'success', 'restart': restart});
      case 'POST /api/sleep':
        asleep = true;
        return _json({'status': 'ok'});
      case 'POST /api/keep_alive':
        return _json({'status': 'ok'});
      case 'GET /api/config':
        return _json(config);
      case 'PATCH /api/config':
        final updates = jsonDecode(request.body) as Map<String, dynamic>;
        final next = updates.remove('http_password');
        if (next is String) {
          password = next;
          config['http_auth_enabled'] = next.isNotEmpty;
        }
        if (updates['device_name'] is String) {
          systemInfo['device_name'] = updates['device_name'];
        }
        return _apply(updates);
      case 'POST /api/config':
        final raw = jsonDecode(request.body) as Map<String, dynamic>;
        rawConfigs.add(raw);
        if (raw['http_password'] case final String next) password = next;
        return _apply({...raw}..remove('http_password'));
      case 'POST /api/display-image':
        final upload = Upload(null, parseMultipart(request));
        uploads.add(upload);
        // As the frame does: panel data can't be shown, a thumbnail can
        picture = upload.parts
            .where((p) => p.field == 'thumbnail')
            .firstOrNull
            ?.bytes;
        pictureless = picture == null;
        return _json({'status': 'success'});
      case 'POST /api/display':
        currentImage =
            (jsonDecode(request.body) as Map<String, dynamic>)['filepath']
                as String;
        return _json({'status': 'success'});
      case 'GET /api/current_image':
        if (pictureless) return http.Response('No image', 404);
        return http.Response.bytes(
          picture ?? pictureOf(currentImage),
          200,
          headers: {'content-type': 'image/png'},
        );
      case 'POST /api/rotate':
        await drawn;
        _rotate();
        return _json({'status': 'success'});
      case 'GET /api/albums':
        return _json([
          for (final name in albums.keys)
            {'name': name, 'enabled': albumEnabled[name] ?? true},
        ]);
      case 'POST /api/albums':
        final name =
            (jsonDecode(request.body) as Map<String, dynamic>)['name']
                as String;
        albums.putIfAbsent(name, () => []);
        albumEnabled.putIfAbsent(name, () => true);
        return _json({'status': 'success'});
      case 'DELETE /api/albums':
        final name = q['name'];
        if (name == null || !albums.containsKey(name)) {
          return http.Response('{"error":"no such album"}', 404);
        }
        albums.remove(name);
        albumEnabled.remove(name);
        return _json({'status': 'success'});
      case 'PUT /api/albums/enabled':
        final name = q['name'];
        if (name == null || !albums.containsKey(name)) {
          return http.Response('{"error":"no such album"}', 404);
        }
        albumEnabled[name] =
            (jsonDecode(request.body) as Map<String, dynamic>)['enabled']
                as bool;
        return _json({'status': 'success'});
      case 'GET /api/images':
        final album = q['album'] ?? '';
        final files = albums[album];
        if (files == null) return http.Response('{"error":"no album"}', 404);
        return _json([
          for (final f in files)
            {
              'filename': f,
              'album': album,
              // Older uploads (anything but .epdgz here) have no thumbnail.
              'thumbnail': f.endsWith('.epdgz')
                  ? f.replaceAll('.epdgz', '.jpg')
                  : null,
            },
        ]);
      case 'GET /api/image':
        return http.Response.bytes(
          tinyPng,
          200,
          headers: {'content-type': 'image/png'},
        );
      case 'POST /api/upload':
        final album = q['album'] ?? 'Default';
        final parts = parseMultipart(request);
        uploads.add(Upload(album, parts));
        albums
            .putIfAbsent(album, () => [])
            .add(parts.firstWhere((p) => p.field == 'image').filename);
        return _json({'status': 'success'});
      case 'POST /api/delete':
        final path =
            (jsonDecode(request.body) as Map<String, dynamic>)['filepath']
                as String;
        final slash = path.indexOf('/');
        final removed =
            albums[path.substring(0, slash)]?.remove(
              path.substring(slash + 1),
            ) ??
            false;
        return removed
            ? _json({'status': 'success'})
            : http.Response('{"error":"not found"}', 404);
      case 'POST /api/move':
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final path = body['filepath'] as String;
        final slash = path.indexOf('/');
        final name = path.substring(slash + 1);
        final from = albums[path.substring(0, slash)];
        final to = albums[body['album']];
        if (from == null || !from.contains(name)) {
          return http.Response('Image not found', 404);
        }
        if (to == null) return http.Response('Album not found', 404);
        if (to.contains(name)) {
          return http.Response('That album has an image of the same name', 409);
        }
        from.remove(name);
        to.add(name);
        return _json({'status': 'success'});
      case 'GET /api/ota/status':
        final status = otaStatus.length > 1
            ? otaStatus.removeAt(0)
            : otaStatus.first;
        return _json(status);
      case 'PUT /api/ota/channel':
        final channel = jsonDecode(request.body)['channel'];
        otaStatus = [
          {
            'state': 'idle',
            'current_version': otaStatus.first['current_version'],
            'channel': channel,
          },
        ];
        await channelReply;
        return _json({'status': 'success'});
      case 'POST /api/ota/check':
        otaStatus = [...otaAfterCheck];
        return _json({'status': 'success'});
      case 'POST /api/ota/update':
        final target = otaStatus.first;
        if (target['channel'] != null &&
            (request.headers['x-ota-channel'] != target['channel'] ||
                request.headers['x-ota-version'] != target['latest_version'])) {
          return _json({'status': 'error', 'message': 'Check again.'});
        }
        otaStatus = [...otaAfterUpdate];
        await installReply;
        return _json({'status': 'success'});
      case 'GET /api/settings/processing':
        return _json(processingSettings);
      case 'GET /api/settings/palette':
        return _json(paletteSettings);
      case 'POST /api/settings/processing':
        // What is left out goes back to its default
        processingSettings = {
          ...defaultProcessing,
          ...jsonDecode(request.body) as Map<String, dynamic>,
        };
        return _json({'success': true});
      case 'DELETE /api/settings/processing':
        processingSettings = {...defaultProcessing};
        return _json(processingSettings);
      case 'POST /api/settings/palette':
        paletteSettings = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({'success': true});
      case 'DELETE /api/settings/palette':
        paletteSettings = {};
        return _json({'success': true});
      case 'POST /api/trust-certificate':
        final url = jsonDecode(request.body)['url'] as String;
        final own = selfSigned.any(url.startsWith);
        config['ca_cert_servers'] = [
          for (final s in config['ca_cert_servers'] as List? ?? const [])
            if (!url.startsWith('$s')) s,
          if (own) url,
        ];
        config.remove('last_fetch_error');
        return _json({'status': 'success', 'ca_cert_set': own});
      case 'POST /api/format-storage':
        albums
          ..clear()
          ..['Default'] = [];
        systemInfo['storage_used'] = 0;
        return _json({'status': 'success'});
      case 'GET /api/debug/log':
        final log = debugLog;
        return log == null
            ? http.Response('No debug logs available', 404)
            : http.Response.bytes(
                utf8.encode(log),
                200,
                headers: {'content-type': 'text/plain'},
              );
      case 'DELETE /api/debug/log':
        debugLog = null;
        return _json({'status': 'success'});
      case 'POST /api/crash/clear':
        systemInfo['last_crash'] = null;
        return _json({'status': 'success'});
      case 'POST /api/factory-reset':
        factoryReset = true;
        return _json({'status': 'success'});
      default:
        return http.Response('{"error":"not found"}', 404);
    }
  }

  http.Response _refuse(String message) =>
      _json({'status': 'error', 'message': message}, 400);

  /// A value the firmware refuses is reported, and the rest still applies
  /// (config_apply.c).
  http.Response _apply(Map<String, dynamic> updates) {
    String? error;
    bool address(Object? v) =>
        v is String && RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(v);
    final values = Map.of(updates);
    void check(String key, bool Function(Object? v) ok, String message) {
      if (!values.containsKey(key) || ok(values[key])) return;
      values.remove(key);
      error = message;
    }

    check(
      'display_rotation_deg',
      (v) => v == 0 || v == 180,
      'Display rotation must be 0 or 180 degrees',
    );
    check('timezone', (v) => v != '', 'Time zone must not be empty');
    const addresses = {
      'static_ip': 'Invalid static IP address',
      'static_netmask': 'Invalid static netmask',
      'static_gateway': 'Invalid static gateway',
    };
    addresses.forEach((key, message) {
      check(key, (v) => v == '' || address(v), message);
    });
    check(
      'dns_server',
      (v) => v == '' || address(v),
      'Invalid DNS server address',
    );
    if (values['ip_mode'] == 'static') {
      final all = {'static_netmask': '255.255.255.0', ...config, ...values};
      addresses.forEach((key, message) {
        if (address(all[key])) return;
        values.remove('ip_mode');
        error = message;
      });
    }
    values.removeWhere((key, _) => keeps.contains(key));
    config.addAll(values);
    final message = error;
    return message == null ? _json({'status': 'success'}) : _refuse(message);
  }

  void _rotate() {
    final all = [
      for (final e in albums.entries)
        if (albumEnabled[e.key] ?? true)
          for (final f in e.value) '${e.key}/$f',
    ];
    if (all.isEmpty) return;
    currentImage = all[(all.indexOf(currentImage) + 1) % all.length];
  }
}

/// The parts of a multipart/form-data request.
List<UploadedPart> parseMultipart(http.Request request) {
  final type = request.headers['content-type'] ?? '';
  final boundary = RegExp(r'boundary=(.+)$').firstMatch(type)?.group(1);
  if (boundary == null) return const [];
  final body = request.bodyBytes;
  final delimiter = latin1.encode('--$boundary');
  final parts = <UploadedPart>[];
  var start = _indexOf(body, delimiter, 0);
  while (start >= 0) {
    final headerStart = start + delimiter.length + 2; // CRLF
    final headerEnd = _indexOf(body, latin1.encode('\r\n\r\n'), headerStart);
    if (headerEnd < 0) break;
    final next = _indexOf(body, delimiter, headerEnd);
    if (next < 0) break;
    final headers = latin1.decode(body.sublist(headerStart, headerEnd));
    final field = RegExp(r'name="([^"]*)"').firstMatch(headers)?.group(1);
    final filename = RegExp(
      r'filename="([^"]*)"',
    ).firstMatch(headers)?.group(1);
    // The part's bytes end before the CRLF that precedes the next delimiter.
    final content = body.sublist(headerEnd + 4, next - 2);
    if (field != null) {
      parts.add(UploadedPart(field, filename ?? '', content));
    }
    start = next;
    if (body.length >= next + delimiter.length + 2 &&
        body[next + delimiter.length] == 0x2d) {
      break; // closing "--boundary--"
    }
  }
  return parts;
}

int _indexOf(Uint8List haystack, List<int> needle, int from) {
  outer:
  for (var i = from; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// The setup hotspot a frame serves at 192.168.4.1 before it has Wi-Fi.
class FakeSetupAp {
  FakeSetupAp({
    Map<String, dynamic>? info,
    List<Map<String, dynamic>>? networks,
  }) : info = info ?? {},
       networks =
           networks ??
           [
             {'ssid': 'Weak', 'rssi': -80, 'authmode': 3},
             {'ssid': 'HomeNet', 'rssi': -50, 'authmode': 3},
             {'ssid': 'Cafe', 'rssi': -65, 'authmode': 0},
             {'ssid': '', 'rssi': -40, 'authmode': 0},
           ];

  /// /api/provision/info, with the wifi_mode of firmware that knows the
  /// standalone hotspot unless it says otherwise; null makes it 404 like
  /// older firmware.
  Map<String, dynamic>? info;
  final List<Map<String, dynamic>> networks;

  /// Answer for /save.
  String saveReply = 'success';
  int saveStatus = 200;

  /// The form fields of every /save, in order.
  final List<Map<String, String>> saves = [];

  /// Paths this AP does not answer, as if the phone were not on it.
  final Set<String> unreachable = {};

  /// /api/system-info of a frame already in standalone hotspot mode, which
  /// makes the same hotspot as setup but serves its web UI; null: in setup,
  /// whose captive portal answers it with the setup page.
  Map<String, dynamic>? hotspotFrame;

  /// The hotspot frame asks for its API password, hiding its system info
  bool hotspotFrameLocked = false;

  http.Client get client => MockClient(handle);

  Future<http.Response> handle(http.Request request) async {
    if (unreachable.contains(request.url.path)) {
      throw http.ClientException('no route to host');
    }
    switch ('${request.method} ${request.url.path}') {
      case 'GET /api/keep_alive':
        // A frame in hotspot mode serves its web UI, whose keep-alive is POST
        return hotspotFrame == null
            ? http.Response('{"status":"ok"}', 200)
            : http.Response('method not allowed', 405);
      case 'GET /api/provision/info':
        final i = info;
        return i == null
            ? http.Response('not found', 404)
            : http.Response(jsonEncode({'wifi_mode': 'sta', ...i}), 200);
      case 'GET /api/wifi/scan':
        return http.Response(jsonEncode(networks), 200);
      case 'GET /api/system-info':
        final frame = hotspotFrame;
        if (frame == null) return http.Response('<html>setup</html>', 200);
        return hotspotFrameLocked
            ? http.Response('{"error":"authentication required"}', 401)
            : http.Response(jsonEncode(frame), 200);
      case 'POST /save':
        saves.add(request.bodyFields);
        return http.Response(saveReply, saveStatus);
      default:
        return http.Response('not found', 404);
    }
  }
}

/// Serves [handle] on a real socket on the loopback interface, so the app's
/// own http.Client reaches it as it would a frame on the network.
Future<HttpServer> serveFake(
  Future<http.Response> Function(http.Request) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
    final request = http.Request(req.method, req.requestedUri);
    req.headers.forEach((name, values) {
      request.headers[name] = values.join(',');
    });
    request.bodyBytes = body;
    http.Response response;
    try {
      response = await handle(request);
    } catch (_) {
      // An "unreachable" frame: drop the connection without an answer.
      await req.response.detachSocket().then((s) => s.destroy());
      return;
    }
    req.response.statusCode = response.statusCode;
    response.headers.forEach(req.response.headers.set);
    req.response.add(response.bodyBytes);
    await req.response.close();
  });
  return server;
}
