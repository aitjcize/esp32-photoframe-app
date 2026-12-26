import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

/// The phone's browser: records the pages it is asked to open.
class FakeBrowser extends UrlLauncherPlatform with MockPlatformInterfaceMixin {
  final opened = <String>[];

  /// Whether there is a browser at all
  bool opens = true;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return opens;
  }
}
