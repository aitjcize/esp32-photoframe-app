import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/album.dart';
import '../models/config.dart';
import '../models/device.dart';
import '../models/tailscale.dart';
import '../models/wifi_network.dart';
import 'frame_http_client.dart';
import 'server_client.dart';

/// The frame ignores the username; the password is the whole credential.
const String _authUsername = 'photoframe';

/// Basic-auth header for a frame whose HTTP API is password-protected
/// (esp32-photoframe #130). Empty when [password] is empty: the firmware
/// leaves the API open by default and those frames must keep working.
Map<String, String> frameAuthHeaders(String password) => password.isEmpty
    ? const {}
    : {
        'authorization':
            'Basic ${base64Encode(utf8.encode('$_authUsername:$password'))}',
      };

/// Wraps an [http.Client] and attaches the frame's password, or the login on
/// the server, to everything that passes through it. Doing it here rather than
/// at each call site means a request added later cannot silently go out
/// unauthenticated -- [ApiClient] already makes more than twenty, including
/// multipart uploads that build their request object by hand.
class _AuthenticatedClient extends http.BaseClient {
  _AuthenticatedClient(this._inner, this._api);

  final http.Client _inner;
  final ApiClient _api;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    request.headers.addAll(_api._headersFor(url));
    if (_api.route?.leadsTo(url) != true) return _inner.send(request);
    // The login must not follow a redirect to another host
    request.followRedirects = false;
    final response = await _inner.send(request);
    // The server's own words. The frame's 401 comes as another status.
    if (response.statusCode == 401) {
      response.stream.drain<void>().ignore();
      throw const ServerSignedOutException();
    }
    if (response.statusCode != 502) return response;
    final body = await response.stream.toBytes();
    if (_codeIn(body) == 'frame_unreachable') {
      throw NotConnectedException("The server can't reach the frame", url);
    }
    return http.StreamedResponse(
      Stream.value(body),
      502,
      headers: response.headers,
      request: request,
    );
  }

  static Object? _codeIn(List<int> body) {
    try {
      final json = jsonDecode(utf8.decode(body));
      return json is Map ? json['code'] : null;
    } on FormatException {
      return null;
    }
  }

  @override
  void close() => _inner.close();
}

/// The frame is asleep and was not woken: the request was never sent.
class FrameAsleepException implements Exception {
  const FrameAsleepException([this.message = 'The frame is still asleep.']);

  final String message;

  @override
  String toString() => message;
}

/// The frame took a request, and has not answered it in all that time.
class FrameSilentException implements Exception {
  const FrameSilentException();

  @override
  String toString() => 'It did not answer.';
}

/// Requests that act for the user wake a sleeping frame first, see [wake].
/// Those the app makes by itself (keep-alive, refreshes, polling) must not,
/// or the frame would never sleep.
class ApiClient {
  /// Changes when a woken frame comes back at another address, or when the way
  /// to it changes between the network and [route]
  String baseUrl;

  /// The way through the user's server, once known. Requests take it while it
  /// is the [baseUrl].
  ServerRoute? route;

  bool get throughServer => route != null && baseUrl == route!.baseUrl;

  /// Password for the frame's own HTTP API. Empty means the frame is open.
  final String password;

  late final http.Client _client;

  /// Whether [wake] can do anything for this frame
  bool Function() canWake = () => false;

  /// Wakes the frame and waits until it answers, or throws
  /// [FrameAsleepException].
  Future<void> Function()? wake;

  /// Looks for another way to the frame after no connection could be made.
  /// Whether it answers at the [baseUrl] this leaves.
  Future<bool> Function()? reroute;

  /// Whether what answers at [baseUrl] may be another frame. [wake] clears it;
  /// until then no request of the user's is sent there.
  bool unverified = false;

  /// A sleeping frame doesn't refuse a connection, it lets it time out
  static const _connectTimeout = Duration(seconds: 5);

  ApiClient({required this.baseUrl, this.password = '', http.Client? client}) {
    final inner =
        client ??
        frameHttpClient(
          connectTimeout: () =>
              canWake() || reroute != null ? _connectTimeout : null,
        );
    _client = _AuthenticatedClient(inner, this);
  }

  /// By the address: a request can outlive a change of [baseUrl], and neither
  /// the frame nor the server may get the other's credentials.
  Map<String, String> _headersFor(Uri url) {
    final route = this.route;
    return route != null && route.leadsTo(url)
        ? route.headers()
        : frameAuthHeaders(password);
  }

  /// Runs [send], and once more by another way or after waking the frame if it
  /// could not be connected to. Any other failure may have reached the frame. [timeout] is
  /// for each attempt, not the wake.
  Future<T> _awake<T>(
    Future<T> Function() send, {
    bool wake = true,
    Duration? timeout,
  }) async {
    Future<T> attempt() => timeout == null ? send() : send().timeout(timeout);
    final waker = this.wake;
    if (!wake || waker == null) return attempt();
    if (!unverified) {
      try {
        return await attempt();
      } on NotConnectedException {
        if (await reroute?.call() ?? false) {
          try {
            return await attempt();
          } on NotConnectedException {
            if (!canWake()) rethrow;
          }
        } else if (!canWake()) {
          rethrow;
        }
      }
    }
    await waker();
    return attempt();
  }

  /// Headers for fetching a device image from outside this client: the image
  /// widgets are handed [getImageUrl] and do their own fetching, so they never
  /// pass through the wrapper above.
  Map<String, String> get imageHeaders => _headersFor(Uri.parse('$baseUrl/'));

  /// The longest [finish] holds up [dispose]: a frame that lost its power
  /// never answers.
  static const _finishing = Duration(minutes: 2);
  int _unfinished = 0;
  bool _disposed = false;
  bool _gaveUp = false;
  Timer? _giveUp;

  /// Runs [work], and stays open until it is done also when disposed
  /// meanwhile, as closing would fail its requests.
  Future<T> finish<T>(Future<T> Function() work) async {
    _unfinished++;
    try {
      return await work();
    } catch (_) {
      if (_gaveUp) throw const FrameSilentException();
      rethrow;
    } finally {
      if (--_unfinished == 0 && _disposed) {
        _giveUp?.cancel();
        _client.close();
      }
    }
  }

  /// Waits for what must [finish], unless [now].
  void dispose({bool now = false}) {
    if (now || _unfinished == 0) {
      _disposed = true;
      _giveUp?.cancel();
      return _client.close();
    }
    if (_disposed) return;
    _disposed = true;
    _giveUp = Timer(_finishing, () {
      _gaveUp = true;
      _client.close();
    });
  }

  Uri _uri(String path, [Map<String, String>? queryParams]) {
    return Uri.parse('$baseUrl$path').replace(queryParameters: queryParams);
  }

  // --- System ---

  /// Whether the frame answers, even with a 401
  Future<bool> isUp() async {
    final response = await _client.get(_uri('/api/time'));
    return response.statusCode == 200 || response.statusCode == 401;
  }

  Future<SystemInfo> getSystemInfo({
    bool wake = false,
    Duration? timeout,
  }) async {
    final response = await _awake(
      () => _client.get(_uri('/api/system-info')),
      wake: wake,
      timeout: timeout,
    );
    _checkResponse(response);
    return SystemInfo.fromJson(jsonDecode(response.body));
  }

  Future<Map<String, dynamic>> getRawSystemInfo() async {
    final response = await _client.get(_uri('/api/system-info'));
    _checkResponse(response);
    return jsonDecode(response.body);
  }

  Future<BatteryInfo> getBattery() async {
    final response = await _client.get(_uri('/api/battery'));
    _checkResponse(response);
    return BatteryInfo.fromJson(jsonDecode(response.body));
  }

  /// The temperature and humidity where the frame is, if it can tell
  Future<SensorInfo?> getSensor() async {
    final response = await _client.get(_uri('/api/sensor'));
    _checkResponse(response);
    return SensorInfo.fromJson(jsonDecode(response.body));
  }

  Future<void> sleep() async {
    final response = await _client.post(_uri('/api/sleep'));
    _checkResponse(response);
  }

  Future<void> keepAlive() async {
    final response = await _client.post(_uri('/api/keep_alive'));
    _checkResponse(response);
  }

  /// Set the frame's clock: only a frame in hotspot mode, which has no time
  /// server, takes it (esp32-photoframe #90)
  Future<void> setTime(DateTime time) async {
    final response = await _client.post(
      _uri('/api/time'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'timestamp': time.millisecondsSinceEpoch ~/ 1000}),
    );
    _checkResponse(response);
  }

  // --- WiFi ---

  /// The networks the frame sees, strongest first
  Future<List<WifiNetwork>> scanWifi() async {
    final response = await _awake(() => _client.get(_uri('/api/wifi/scan')));
    _checkResponse(response);
    return (jsonDecode(response.body) as List)
        .map((e) => WifiNetwork.fromJson(e as Map<String, dynamic>))
        .where((n) => n.ssid.isNotEmpty)
        .toList();
  }

  /// How long a WiFi mode switch may take to answer
  static Duration wifiModeTimeout = const Duration(seconds: 45);

  /// Switch the frame to its own hotspot ("hotspot") or to a network ("sta",
  /// with [ssid]; no [password] keeps the saved network's). The frame joins
  /// the network before switching, and restarts into the new mode, a hotspot
  /// with a new password, which the result names.
  Future<WifiModeResult> setWifiMode(
    String mode, {
    String? ssid,
    String? password,
  }) async {
    // Bounded: the frame tries the network for up to 15 s before answering
    final response = await _awake(
      () => _client.post(
        _uri('/api/wifi/mode'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'mode': mode,
          if (ssid != null) 'ssid': ssid,
          if (password != null && password.isNotEmpty) 'password': password,
        }),
      ),
      timeout: wifiModeTimeout,
    );
    _checkResponse(response);
    final data = jsonDecode(response.body) as Map;
    return WifiModeResult(
      restart: data['restart'] == true,
      hotspotSsid: data['ssid'] as String?,
      hotspotPassword: data['password'] as String?,
    );
  }

  // --- Config ---

  Future<DeviceConfig> getConfig({bool wake = false}) async {
    final response = await _awake(
      () => _client.get(_uri('/api/config')),
      wake: wake,
    );
    _checkResponse(response);
    return DeviceConfig.fromJson(jsonDecode(response.body));
  }

  Future<void> updateConfig(
    Map<String, dynamic> updates, {
    Duration? timeout,
  }) async {
    final response = await _awake(
      () => _client.patch(
        _uri('/api/config'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(updates),
      ),
      timeout: timeout,
    );
    _checkResponse(response);
  }

  // --- Tailscale ---

  Future<TailscaleStatus> getTailscale({bool wake = false}) async {
    final response = await _awake(
      () => _client.get(_uri('/api/tailscale')),
      wake: wake,
      timeout: const Duration(seconds: 10),
    );
    _checkResponse(response);
    return TailscaleStatus.fromJson(jsonDecode(response.body));
  }

  /// 'enable', 'disable' or 'forget'. The frame restarts to do it.
  Future<void> changeTailscale(String action) async {
    final response = await _awake(
      () => _client.put(
        _uri('/api/tailscale'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': action}),
      ),
      timeout: const Duration(seconds: 15),
    );
    _checkResponse(response);
  }

  // --- Display ---

  Future<void> displayImage(
    Uint8List imageBytes,
    String filename, {
    Uint8List? thumbnailBytes,
    String? thumbnailFilename,
  }) async {
    // Built anew for each attempt: a request can be sent only once
    final response = await _awake(() async {
      final request = http.MultipartRequest('POST', _uri('/api/display-image'));
      request.files.add(
        http.MultipartFile.fromBytes('image', imageBytes, filename: filename),
      );
      if (thumbnailBytes != null) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'thumbnail',
            thumbnailBytes,
            filename: thumbnailFilename ?? 'thumb_$filename',
          ),
        );
      }
      return http.Response.fromStream(await _client.send(request));
    });
    _checkResponse(response);
  }

  Future<void> displayByPath(String filepath) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/display'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'filepath': filepath}),
      ),
    );
    _checkResponse(response);
  }

  /// The picture on the frame, as a JPEG, PNG or BMP. A 404 when it shows
  /// none, or one it has no thumbnail of.
  Future<Uint8List> getCurrentImage() async {
    final response = await _client.get(_uri('/api/current_image'));
    _checkResponse(response);
    return response.bodyBytes;
  }

  Future<void> rotate() async {
    final response = await _awake(() => _client.post(_uri('/api/rotate')));
    _checkResponse(response);
  }

  // --- Albums ---

  Future<List<Album>> getAlbums() async {
    final response = await _client.get(_uri('/api/albums'));
    _checkResponse(response);
    final List<dynamic> data = jsonDecode(response.body);
    return data.map((e) => Album.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> createAlbum(String name) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/albums'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'name': name}),
      ),
    );
    _checkResponse(response);
  }

  Future<void> deleteAlbum(String name) async {
    final response = await _awake(
      () => _client.delete(_uri('/api/albums', {'name': name})),
    );
    _checkResponse(response);
  }

  Future<void> setAlbumEnabled(String name, bool enabled) async {
    final response = await _awake(
      () => _client.put(
        _uri('/api/albums/enabled', {'name': name}),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'enabled': enabled}),
      ),
    );
    _checkResponse(response);
  }

  // --- Images ---

  Future<List<PhotoInfo>> getImages(String album, {bool wake = false}) async {
    final response = await _awake(
      () => _client.get(_uri('/api/images', {'album': album})),
      wake: wake,
    );
    _checkResponse(response);
    final List<dynamic> data = jsonDecode(response.body);
    return data
        .map((e) => PhotoInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  String getImageUrl(String filepath) {
    return _uri('/api/image', {'filepath': filepath}).toString();
  }

  Future<void> uploadImage(
    String album,
    Uint8List imageBytes,
    String filename, {
    Uint8List? thumbnailBytes,
    String? thumbnailFilename,
  }) async {
    // Built anew for each attempt: a request can be sent only once
    final response = await _awake(() async {
      final request = http.MultipartRequest(
        'POST',
        _uri('/api/upload', {'album': album}),
      );
      request.files.add(
        http.MultipartFile.fromBytes('image', imageBytes, filename: filename),
      );
      if (thumbnailBytes != null) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'thumbnail',
            thumbnailBytes,
            filename: thumbnailFilename ?? 'thumb_$filename',
          ),
        );
      }
      return http.Response.fromStream(await _client.send(request));
    });
    _checkResponse(response);
  }

  Future<void> deleteImage(String filepath) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/delete'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'filepath': filepath}),
      ),
    );
    _checkResponse(response);
  }

  /// Moves an album image, with its thumbnail, into another album
  /// (esp32-photoframe #182). Older firmware has no such route.
  Future<void> moveImage(String filepath, String album) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/move'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'filepath': filepath, 'album': album}),
      ),
    );
    _checkResponse(response);
  }

  // --- OTA ---

  Future<Map<String, dynamic>> getOtaStatus() async {
    final response = await _client.get(_uri('/api/ota/status'));
    _checkResponse(response);
    return jsonDecode(response.body);
  }

  Future<void> setOtaChannel(String channel) =>
      _sendOta('PUT', '/api/ota/channel', channel: channel);

  // The synchronous check can spend 30 seconds fetching a release.
  Future<void> checkOtaUpdate() =>
      _sendOta('POST', '/api/ota/check', timeout: const Duration(minutes: 1));

  // Older frames have no channel. On newer ones pass the exact offer the
  // user confirmed, even if another client has since switched channels.
  Future<void> startOtaUpdate({({String channel, String version})? target}) =>
      _sendOta('POST', '/api/ota/update', target: target);

  Future<void> _sendOta(
    String method,
    String path, {
    String? channel,
    ({String channel, String version})? target,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final response = await _awake(() {
      // Abort the transport before reading status back. Never retry an
      // install that may have arrived.
      final abort = Completer<void>();
      final request = http.AbortableRequest(
        method,
        _uri(path),
        abortTrigger: abort.future,
      );
      if (channel != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode({'channel': channel});
      }
      if (target != null) {
        request.headers['X-OTA-Channel'] = target.channel;
        request.headers['X-OTA-Version'] = target.version;
      }
      return _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            timeout,
            onTimeout: () {
              abort.complete();
              throw TimeoutException('No reply from the frame');
            },
          );
    });
    _checkStatus(response);
  }

  // The firmware reports some failures with HTTP 200.
  void _checkStatus(http.Response response) {
    _checkResponse(response);
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    if (data['status'] == 'success') return;
    throw ApiException(
      response.statusCode,
      data['message'] as String? ?? 'Unexpected answer from the frame',
    );
  }

  // --- Processing Settings ---

  Future<Map<String, dynamic>> getProcessingSettings() async {
    final response = await _client.get(_uri('/api/settings/processing'));
    _checkResponse(response);
    return jsonDecode(response.body);
  }

  Future<Map<String, dynamic>> getPaletteSettings() async {
    final response = await _client.get(_uri('/api/settings/palette'));
    _checkResponse(response);
    return jsonDecode(response.body);
  }

  /// Takes every setting: the frame resets one that is left out
  Future<void> setProcessingSettings(Map<String, dynamic> settings) =>
      _postSettings('/api/settings/processing', settings);

  /// The colors the panel is measured to show, or a gray panel's tones
  Future<void> setPaletteSettings(Map<String, dynamic> palette) =>
      _postSettings('/api/settings/palette', palette);

  Future<void> _postSettings(String path, Map<String, dynamic> body) async {
    final response = await _awake(
      () => _client.post(
        _uri(path),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ),
    );
    _checkResponse(response);
  }

  // --- Config Backup/Restore ---

  Future<Map<String, dynamic>> getRawConfig() async {
    final response = await _awake(() => _client.get(_uri('/api/config')));
    _checkResponse(response);
    return jsonDecode(response.body);
  }

  Future<void> setRawConfig(Map<String, dynamic> config) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/config'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(config),
      ),
    );
    _checkResponse(response);
  }

  // --- Panel ---

  /// Has a driver board drive another of its panels. Whether it restarts to
  /// do so.
  Future<bool> setPanel(String id) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/panel'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'panel': id}),
      ),
      timeout: const Duration(seconds: 10),
    );
    _checkStatus(response);
    return jsonDecode(response.body)['restart'] == true;
  }

  // --- Certificates ---

  /// Has the frame trust the certificate that the server of a schedule's
  /// [url] shows now. False if it is a public one, which needs no trust.
  Future<bool> trustCertificate(String url) async {
    final response = await _awake(
      () => _client.post(
        _uri('/api/trust-certificate'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'url': url}),
      ),
      timeout: const Duration(seconds: 45),
    );
    _checkStatus(response);
    return jsonDecode(response.body)['ca_cert_set'] == true;
  }

  // --- Storage ---

  /// Erases every picture and album. A large card takes a while.
  Future<void> formatStorage() async {
    final response = await _awake(
      () => _client.post(_uri('/api/format-storage')),
      timeout: const Duration(minutes: 2),
    );
    _checkStatus(response);
  }

  // --- Troubleshooting ---

  /// What the frame logged, oldest first; null if there is nothing.
  Future<String?> getDebugLog() async {
    final response = await _awake(
      () => _client.get(_uri('/api/debug/log')),
      timeout: const Duration(minutes: 1),
    );
    if (response.statusCode == 404) return null;
    _checkResponse(response);
    // A crash may have cut a character short
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<void> clearDebugLog() async {
    final response = await _awake(() => _client.delete(_uri('/api/debug/log')));
    _checkResponse(response);
  }

  /// Forgets the crash that system info tells of.
  Future<void> clearCrash() async {
    final response = await _awake(() => _client.post(_uri('/api/crash/clear')));
    _checkResponse(response);
  }

  // --- Factory Reset ---

  Future<void> factoryReset() async {
    final response = await _awake(
      () => _client.post(_uri('/api/factory-reset')),
    );
    _checkResponse(response);
  }

  // --- Helpers ---

  void _checkResponse(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        response.body,
        retryAfter: parseRetryAfter(response.headers['retry-after']),
      );
    }
  }
}

/// A Retry-After given in seconds, as the frame's lockout sends it. The
/// HTTP-date form is never sent by the frame and is not parsed.
Duration? parseRetryAfter(String? value) {
  final seconds = int.tryParse(value?.trim() ?? '');
  return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
}

class ApiException implements Exception {
  final int statusCode;
  final String body;

  /// How long the frame asked us to wait, from its Retry-After header.
  final Duration? retryAfter;

  const ApiException(this.statusCode, this.body, {this.retryAfter});

  /// The frame demands a password (or rejected the one we sent).
  bool get isUnauthorized => statusCode == 401;

  /// The frame is refusing this client for a while after too many wrong
  /// passwords (esp32-photoframe #130).
  bool get isRateLimited => statusCode == 429;

  /// Whether the answer is one a frame's API gives, and not a web page.
  bool get isJson {
    try {
      return jsonDecode(body) is Map;
    } on FormatException {
      return false;
    }
  }

  /// What went wrong, in the frame's own words. It answers with JSON
  /// (`message` or `error`) or with plain text.
  String get message {
    var text = body.trim();
    try {
      final data = jsonDecode(text);
      if (data is Map) {
        text = [
          for (final key in const ['message', 'error'])
            if (data[key] case final String words) words.trim(),
        ].firstWhere((words) => words.isNotEmpty, orElse: () => '');
      }
    } on FormatException {
      // Plain text
    }
    return text.isEmpty || text.startsWith('<')
        ? 'the frame answered with HTTP $statusCode'
        : text;
  }

  @override
  String toString() => message;
}
