import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:esp32_photoframe_app/services/bluetooth_setup.dart';
import 'package:esp32_photoframe_app/services/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

import 'support/fake_ble.dart';

void main() {
  const qr = WifiQr(
    ssid: 'PhotoFrame - 01ABC',
    password: 'abcdefghijkl',
    type: 'WPA',
  );
  test('only connectable setup advertisements with a complete ID match', () {
    SetupFrame? advertised(
      String name, {
      bool setup = true,
      bool connectable = true,
    }) => SetupFrame.advertised(
      BleDevice(
        deviceId: 'id',
        name: name,
        services: setup ? [BluetoothSetup.service] : [],
        connectable: connectable,
      ),
    );
    expect(advertised('PF-01ABC')?.ssid, qr.ssid);
    // The radio that stays on while the frame sleeps
    final asleep = advertised('PF-01ABC', setup: false)!;
    expect((asleep.bleId, asleep.wakeId), (null, 'id'));
    expect(advertised('PhotoFrame 01ABC', setup: false), isNull);
    final both = SetupFrame.merge([asleep, advertised('PF-01ABC')!]).single;
    expect((both.bleId, both.wakeId), ('id', 'id'));
    expect(advertised('PF-01ABC', connectable: false), isNull);
    expect(advertised('PF-01AB'), isNull);
    expect(advertised('PF-01ABZ'), isNull);
    final ble = advertised('PF-01ABC')!;
    final wifi = SetupFrame(qr.ssid, -20);
    for (final pair in [
      [ble, wifi],
      [wifi, ble],
    ]) {
      final found = SetupFrame.merge([
        ...pair,
        const SetupFrame('PhotoFrame - 01ABD', -50),
        wifi,
      ]);
      expect(found.length, 2);
      expect(found.first.bleId, 'id');
    }
  });

  test('open legacy QR cannot authorize a BLE connection', () async {
    await expectLater(
      BluetoothSetup().connect(
        SetupFrame(qr.ssid, -50, bleId: 'test'),
        WifiQr(ssid: qr.ssid, password: '', type: 'nopass'),
      ),
      throwsFormatException,
    );
  });

  group('a frame that fell asleep in setup', () {
    late FakeBle ble;
    late BluetoothSetup setup;
    late int wakes;
    // Inside the test: the plugin's queue belongs to the clock it is made under
    void start() {
      ble = FakeBle()..named = {'n32': 'PF-01ABC'};
      UniversalBle.setInstance(ble);
      setup = BluetoothSetup(onPhone: true);
      wakes = 0;
    }

    // Another frame in setup must never be taken for this one
    void boot(String id, String name) {
      ble.setup.add(id);
      ble.updateScanResult(
        BleDevice(
          deviceId: id,
          name: name,
          services: const [BluetoothSetup.service],
        ),
      );
    }

    // [result] is 'pending' until connect() ends, then its error or null
    Object? result;
    void connect() {
      result = 'pending';
      unawaited(
        setup
            .connect(
              SetupFrame(qr.ssid, -50, wakeId: 'n32'),
              qr,
              onWake: () => wakes++,
            )
            .then<void>(
              (_) => result = null,
              onError: (Object e) => result = e,
            ),
      );
    }

    // In small steps: each await in connect() starts its timer late
    Future<void> pass(WidgetTester tester, int seconds) async {
      for (var i = 0; i < seconds * 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        // The scan stream finishes cancelling outside the fake clock
        await tester.runAsync(() async {});
      }
    }

    testWidgets('is woken, found once it has started and connected', (
      tester,
    ) async {
      start();
      ble.onPress = (_) {
        Timer(const Duration(seconds: 5), () => boot('other', 'PF-0FFFF'));
        Timer(const Duration(seconds: 20), () => boot('c5', 'PF-01ABC'));
      };
      connect();
      await pass(tester, 4);
      expect(wakes, 0);
      await pass(tester, 3);
      expect(wakes, 1);
      await pass(tester, 10);
      expect(result, 'pending');
      await pass(tester, 15);
      expect(result, isNull);
      expect(ble.calls.where((c) => c.startsWith('connect')), [
        'connect n32',
        'connect c5',
      ]);
      expect(ble.calls.where((c) => c == 'stop').length, 2);
    });

    testWidgets('is not signalled if it woke by itself', (tester) async {
      start();
      ble
        ..named['c5'] = 'PF-01ABC'
        ..setup = {'c5'};
      connect();
      await pass(tester, 2);
      expect(result, isNull);
      expect(wakes, 0);
      expect(ble.calls, isNot(contains('connect n32')));
    });

    testWidgets('that never starts is given up on', (tester) async {
      start();
      connect();
      await pass(tester, 55);
      expect(result, isA<WakeException>());
      expect(ble.calls.last, 'stop');
    });

    testWidgets('is left alone once setup is closed', (tester) async {
      start();
      connect();
      await pass(tester, 1);
      unawaited(setup.close());
      await pass(tester, 1);
      expect(result, isNull);
      expect(ble.calls, isNot(contains('connect n32')));
      expect(ble.calls.last, 'stop');

      setup = BluetoothSetup(onPhone: true);
      connect();
      await pass(tester, 8);
      expect(wakes, 1);
      unawaited(setup.close());
      await pass(tester, 1);
      boot('c5', 'PF-01ABC');
      await pass(tester, 1);
      expect(result, isNull);
      expect(ble.calls.last, 'stop');
      expect(ble.calls, isNot(contains('connect c5')));
    });
  });

  for (final corrupt in [false, true]) {
    test(
      'encrypted setup with short ATT pages, tampered reply = $corrupt',
      () async {
        final challenge = Uint8List.fromList(List.generate(16, (i) => i));
        final key = SecretKey(
          (await Sha256().hash(
            utf8.encode('ESP Frame setup v1\nPhotoFrame - 01ABC\nabcdefghijkl'),
          )).bytes,
        );
        final cipher = AesGcm.with256bits();
        final request = BytesBuilder();
        const command = 'save:ssid=Cafe&password=hello%26world';
        const result =
            '{"hotspot_ssid":"PhotoFrame - 01ABC","wifi_mode":"sta"}';
        late List<int> reply;
        var busy = true;
        var offset = 0;
        final exchange = SetupExchange(
          qr,
          read: (initial) async {
            if (initial) return challenge;
            if (busy) {
              busy = false;
              return Uint8List.fromList([0]);
            }
            final more = reply.length - offset > 20;
            return Uint8List.fromList([
              more ? 1 : 2,
              ...reply.skip(offset).take(20),
            ]);
          },
          write: (packet) async {
            expect(packet.length, lessThanOrEqualTo(20));
            if (packet.first == 3) {
              expect(packet.length, 1);
              offset += 20;
              return;
            }
            request.add(packet.sublist(1));
            if (packet.first == 1) return;
            expect(packet.first, 2);
            final box = SecretBox.fromConcatenation(
              request.takeBytes(),
              nonceLength: 12,
              macLength: 16,
            );
            expect(box.nonce.first, lessThan(128));
            expect(
              utf8.decode(
                await cipher.decrypt(box, secretKey: key, aad: challenge),
              ),
              command,
            );
            final nonce = Uint8List.fromList(box.nonce);
            nonce[0] |= 128;
            final response = await cipher.encrypt(
              utf8.encode(result),
              secretKey: key,
              nonce: nonce,
              aad: challenge,
            );
            reply = [...response.cipherText, ...response.mac.bytes];
            if (corrupt) reply.last ^= 1;
          },
        );
        if (corrupt) {
          await expectLater(
            exchange.request(command),
            throwsA(isA<SecretBoxAuthenticationError>()),
          );
        } else {
          expect(await exchange.request(command), result);
        }
      },
    );
  }

  test('tells an answer lost after sending from a request not sent', () async {
    Future<String> request({required bool sent}) {
      const qr = WifiQr(ssid: 'PhotoFrame - 1', password: 'p', type: 'WPA');
      return SetupExchange(
        qr,
        read: (challenge) async =>
            challenge ? Uint8List(16) : throw TimeoutException('No answer'),
        write: (_) async {
          if (!sent) throw StateError('Connection lost');
        },
      ).request('save:');
    }

    await expectLater(request(sent: true), throwsA(isA<SetupReplyLost>()));
    await expectLater(request(sent: false), throwsStateError);
  });
}
