import 'package:esp32_photoframe_app/screens/settings/rotation_page.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
    frame.config.addAll({
      'ca_cert_set': false,
      'ca_cert_servers': <String>[],
      'rotate_schedules': [
        for (final (i, url) in [
          'https://nas.home:8443/a',
          'https://nas.home:8443/b',
          'http://plain.home/c',
        ].indexed)
          {
            'id': '0000000$i',
            'cron': ['$i 8 *'],
            'source': 'url',
            'url': url,
          },
      ],
    });
  });

  Future<void> open(WidgetTester tester) async {
    final provider = await connectedProvider(frame);
    await provider.refreshAll();
    await pumpScreen(tester, provider, const RotationPage());
    await tester.pumpAndSettle();
  }

  testWidgets('a server with a new certificate is trusted again', (
    tester,
  ) async {
    frame.config['last_fetch_error'] = 'certificate verify failed';
    frame.selfSigned = {'https://nas.home:8443'};
    await open(tester);
    expect(find.text('certificate verify failed'), findsOne);
    // Once for its two schedules, and not for one without a certificate
    expect(find.text('nas.home:8443'), findsOne);
    expect(find.text('plain.home'), findsNothing);
    expect(find.textContaining('checked as for any website'), findsOne);

    await tester.tap(find.text('nas.home:8443'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trust'));
    await tester.pumpAndSettle();
    expect(find.textContaining('now trusts the certificate'), findsOne);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.textContaining("this server's own certificate"), findsOne);
    expect(find.text('certificate verify failed'), findsNothing);
  });

  testWidgets('a public certificate, and a server that does not answer', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('nas.home:8443'));
    await tester.pumpAndSettle();
    frame.refusals['POST /api/trust-certificate'] = 'Could not connect';
    await tester.tap(find.text('Trust'));
    await tester.pumpAndSettle();
    expect(find.text('Could not connect'), findsOne);
    frame.refusals.clear();
    await tester.tap(find.text('Trust'));
    await tester.pumpAndSettle();
    expect(find.textContaining('is a public one'), findsOne);
  });

  testWidgets('firmware that trusts none has no such list', (tester) async {
    frame.config
      ..remove('ca_cert_set')
      ..remove('ca_cert_servers');
    await open(tester);
    expect(find.text('From the web'), findsNothing);
  });
}
