// The end-to-end flows of integration_test/flows.dart, run headless: the app
// talks to the fake frame over a real loopback socket, with no device
// needed. On a device: flutter test integration_test -d <device id>.
import '../integration_test/flows.dart';

void main() => appFlows(onDevice: false);
