import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens [page] in the phone's browser, or says where it is if that fails.
Future<void> openInBrowser(BuildContext context, Uri page) async {
  final messenger = ScaffoldMessenger.of(context);
  var opened = false;
  try {
    opened = await launchUrl(page, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('Could not open the browser: $e');
  }
  if (!opened) messenger.showSnackBar(SnackBar(content: Text('See $page')));
}
