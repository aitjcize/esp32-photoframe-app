import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:esp32_photoframe_app/services/bluetooth_setup.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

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
    expect(advertised('PF-01ABC', setup: false), isNull);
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
        'test',
        WifiQr(ssid: qr.ssid, password: '', type: 'nopass'),
      ),
      throwsFormatException,
    );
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
}
