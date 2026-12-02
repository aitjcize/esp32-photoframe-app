// On a device or simulator:
//   flutter test integration_test -d <device id> \
//     --dart-define=E2E_CLEAR_APP_DATA=true
// The flows clear the app's saved frames and passwords on that device first,
// so they only run with that opt-in. The same flows run headless in the
// regular suite, see test/integration_flows_test.dart.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'flows.dart';

const _clearAppData = bool.fromEnvironment('E2E_CLEAR_APP_DATA');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group(
    'app flows',
    () => appFlows(onDevice: true),
    skip: _clearAppData
        ? false
        : 'clears the app data on the device: pass '
              '--dart-define=E2E_CLEAR_APP_DATA=true to run',
  );
}
