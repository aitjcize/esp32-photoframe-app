import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:universal_ble/universal_ble.dart';

import 'bluetooth_wake.dart';
import 'wifi_qr.dart';

class SetupFrame {
  const SetupFrame(this.ssid, this.signal, {this.bleId, this.wakeId});
  final String ssid;
  final int? signal;

  /// The frame's own setup service, while it is awake.
  final String? bleId;

  /// A separate radio that stays on while the frame sleeps, and wakes it.
  final String? wakeId;

  static SetupFrame? advertised(BleDevice device) {
    final name = device.rawName ?? '';
    if (device.connectable == false ||
        !RegExp(r'^PF-[0-9A-F]{5}$').hasMatch(name)) {
      return null;
    }
    // Both radios use this name. Only the frame itself has the service.
    final awake = device.services.contains(BluetoothSetup.service);
    return SetupFrame(
      'PhotoFrame - ${name.substring(3)}',
      device.rssi,
      bleId: awake ? device.deviceId : null,
      wakeId: awake ? null : device.deviceId,
    );
  }

  // BLE identifiers differ between phones. The setup SSID is on both
  // transports and in the QR that authorizes this particular frame.
  static List<SetupFrame> merge(Iterable<SetupFrame> frames) {
    final byName = <String, SetupFrame>{};
    for (final frame in frames) {
      final old = byName[frame.ssid];
      if (old == null) {
        byName[frame.ssid] = frame;
        continue;
      }
      final stronger = (frame.signal ?? -128) > (old.signal ?? -128);
      byName[frame.ssid] = SetupFrame(
        frame.ssid,
        stronger ? frame.signal : old.signal,
        bleId: frame.bleId ?? old.bleId,
        wakeId: frame.wakeId ?? old.wakeId,
      );
    }
    return byName.values.toList();
  }
}

/// Foreground setup only. An authenticated response is required even when
/// the frame is about to restart. Never retry a save on another transport.
class BluetoothSetup {
  BluetoothSetup({bool? onPhone})
    : _onPhone = onPhone ?? (Platform.isAndroid || Platform.isIOS);
  final bool _onPhone;

  static const service = '94df3000-3bdb-479b-a07c-64a420e18c1b';
  static const _challenge = '94df3001-3bdb-479b-a07c-64a420e18c1b';
  static const _data = '94df3002-3bdb-479b-a07c-64a420e18c1b';
  static const _timeout = Duration(seconds: 8);

  /// The radio that stays on advertises every few seconds.
  static const _scanTime = Duration(seconds: 5);

  /// A cold boot until the frame advertises its setup service.
  static const _bootTime = Duration(seconds: 45);
  String? _id;
  SetupExchange? _exchange;
  final _stop = Completer<void>();
  bool get _closed => _stop.isCompleted;

  Future<List<SetupFrame>> scan() => _scan(_scanTime);

  /// Ends early once [until] is found awake.
  Future<List<SetupFrame>> _scan(Duration time, {String? until}) async {
    if (!_onPhone) return [];
    await UniversalBle.requestPermissions().timeout(
      const Duration(seconds: 60),
    );
    if (_closed) return [];
    final state = await UniversalBle.getBluetoothAvailabilityState().timeout(
      _timeout,
    );
    if (_closed || state != AvailabilityState.poweredOn) {
      return [];
    }
    final found = <SetupFrame>[];
    final awake = Completer<void>();
    final sub = UniversalBle.scanStream.listen((device) {
      final frame = SetupFrame.advertised(device);
      if (frame == null) return;
      found.add(frame);
      if (frame.ssid == until && frame.bleId != null && !awake.isCompleted) {
        awake.complete();
      }
    }, onError: (Object _) {});
    try {
      // No service filter: the radio of a sleeping frame has none to match
      await UniversalBle.startScan().timeout(_timeout);
      await Future.any([
        _stop.future,
        awake.future,
      ]).timeout(time, onTimeout: () {});
    } finally {
      await sub.cancel();
      await UniversalBle.stopScan().timeout(_timeout);
    }
    return SetupFrame.merge(found);
  }

  /// Wakes [frame] first if it sleeps, telling [onWake].
  Future<void> connect(
    SetupFrame frame,
    WifiQr qr, {
    void Function()? onWake,
  }) async {
    if (_closed || qr.password.length != 12 || qr.type.toUpperCase() != 'WPA') {
      throw const FormatException('Scan the setup QR code on this frame.');
    }
    final id = await _awakeId(frame, onWake);
    if (_closed || id == null) {
      if (_closed) return;
      throw const WakeException(
        "Could not find the frame's setup over Bluetooth. Move closer and try "
        'again.',
      );
    }
    _id = id;
    await UniversalBle.connect(id, timeout: _timeout);
    if (_closed) {
      await _disconnect(id);
      return;
    }
    final services = await UniversalBle.discoverServices(id, timeout: _timeout);
    if (!services.any((s) => s.uuid == service)) {
      throw const FormatException('Missing setup service');
    }
    if (_closed) return;
    _exchange = SetupExchange(
      qr,
      read: (challenge) => UniversalBle.read(
        id,
        service,
        challenge ? _challenge : _data,
        timeout: _timeout,
      ),
      write: (bytes) => UniversalBle.write(
        id,
        service,
        _data,
        bytes,
        withoutResponse: false,
        timeout: _timeout,
      ),
    );
  }

  Future<String?> _awakeId(SetupFrame frame, void Function()? onWake) async {
    final wakeId = frame.wakeId;
    if (wakeId == null) return frame.bleId;
    Future<String?> find(Duration time) async {
      for (final found in await _scan(time, until: frame.ssid)) {
        if (found.ssid == frame.ssid && found.bleId != null) return found.bleId;
      }
      return null;
    }

    // Look again: scanning the QR takes long enough to fall asleep or wake
    final id = await find(_scanTime);
    if (id != null || _closed) return id;
    onWake?.call();
    await BluetoothWake.wake(wakeId);
    return _closed ? null : find(_bootTime);
  }

  Future<String> request(String command) => _exchange!.request(command);

  Future<void> close() async {
    if (!_closed) _stop.complete();
    _exchange = null;
    final id = _id;
    _id = null;
    if (id != null) await _disconnect(id);
  }

  Future<void> _disconnect(String id) async {
    try {
      await UniversalBle.disconnect(id, timeout: const Duration(seconds: 2));
    } catch (_) {
      // A configured frame may already have rebooted.
    }
  }
}

/// The frame has the whole request, but the link broke before its answer.
class SetupReplyLost implements Exception {
  const SetupReplyLost(this.cause);
  final Object cause;

  @override
  String toString() => 'No answer from the frame ($cause)';
}

class SetupExchange {
  SetupExchange(WifiQr qr, {required this.read, required this.write})
    : _key = Sha256()
          .hash(utf8.encode('ESP Frame setup v1\n${qr.ssid}\n${qr.password}'))
          .then((hash) => SecretKey(hash.bytes));

  final Future<SecretKey> _key;
  final Future<Uint8List> Function(bool challenge) read;
  final Future<void> Function(Uint8List bytes) write;
  final _cipher = AesGcm.with256bits();

  Future<String> request(String command) async {
    final text = utf8.encode(command);
    if (text.length > 768) {
      throw const FormatException('Setup request too long');
    }
    final challenge = await read(true);
    if (challenge.length != 16) throw const FormatException('Bad challenge');
    final key = await _key;
    final nonce = _cipher.newNonce();
    nonce[0] &= 0x7f;
    final box = await _cipher.encrypt(
      text,
      secretKey: key,
      nonce: nonce,
      aad: challenge,
    );
    final bytes = box.concatenation();
    // Acknowledged writes fit even the minimum ATT MTU of 23.
    for (var offset = 0; offset < bytes.length; offset += 19) {
      final end = min(offset + 19, bytes.length);
      await write(
        Uint8List.fromList([
          end == bytes.length ? 2 : 1,
          ...bytes.sublist(offset, end),
        ]),
      );
    }

    try {
      return await _reply(nonce, key, challenge);
    } on FormatException {
      rethrow;
    } on SecretBoxAuthenticationError {
      rethrow;
    } catch (e) {
      throw SetupReplyLost(e);
    }
  }

  Future<String> _reply(
    List<int> nonce,
    SecretKey key,
    List<int> challenge,
  ) async {
    final timer = Stopwatch()..start();
    final reply = BytesBuilder();
    while (timer.elapsed < const Duration(seconds: 30)) {
      final page = await read(false);
      if (page.length == 1 && page.first == 0 && reply.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        continue;
      }
      if (page.length < 2 ||
          (page.first != 1 && page.first != 2) ||
          reply.length + page.length - 1 > 6144) {
        throw const FormatException('Invalid setup response');
      }
      reply.add(page.sublist(1));
      if (page.first == 2) {
        nonce[0] |= 0x80;
        final message = SecretBox.fromConcatenation(
          Uint8List.fromList([...nonce, ...reply.takeBytes()]),
          nonceLength: 12,
          macLength: 16,
        );
        return utf8.decode(
          await _cipher.decrypt(message, secretKey: key, aad: challenge),
        );
      }
      await write(Uint8List.fromList([3]));
    }
    throw TimeoutException('No setup confirmation');
  }
}
