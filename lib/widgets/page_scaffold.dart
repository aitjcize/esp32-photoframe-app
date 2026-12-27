import 'package:flutter/material.dart';

/// A [Scaffold] whose body stays clear of the screen's sides, where a foldable
/// phone shows the time (iPhone Duo) and one held sideways has its camera. The
/// app bar and the bottom bar see to that themselves.
class PageScaffold extends StatelessWidget {
  const PageScaffold({
    super.key,
    this.appBar,
    required this.body,
    this.bottomNavigationBar,
    this.floatingActionButton,
  });

  final PreferredSizeWidget? appBar;
  final Widget body;
  final Widget? bottomNavigationBar;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: appBar,
    body: SafeArea(top: false, bottom: false, child: body),
    bottomNavigationBar: bottomNavigationBar,
    floatingActionButton: floatingActionButton,
  );
}
