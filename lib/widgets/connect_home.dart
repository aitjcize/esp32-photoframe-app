import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../providers/server_provider.dart';
import '../screens/server_settings_screen.dart';
import '../services/pages.dart';
import 'dialogs.dart';
import 'sheets.dart';

const _connect = '+home';

/// Chooses one of [widgets], or of [first] before them. Those of Home Assistant
/// are left out if the server has none, except [now]: connecting it is offered
/// in their place. Returns null if nothing was chosen.
Future<String?> pickWidget(
  BuildContext context,
  PagesData data,
  String title,
  Iterable<PageWidget> widgets, {
  String now = '',
  Map<String, String> first = const {},
  Map<String, String> firstAbout = const {},
  Map<String, IconData> firstIcons = const {},
}) async {
  final offered = [
    for (final w in widgets)
      if (data.kit.offers(w) || w.id == now) w,
  ];
  final more = !widgets.every(data.kit.offers);
  final id = await pickOne<String>(
    context,
    title,
    {
      ...first,
      for (final w in offered) w.id: w.name,
      if (more) _connect: 'Connect Home Assistant',
    },
    now,
    about: {
      ...firstAbout,
      for (final w in offered) w.id: w.description,
      if (more)
        _connect:
            'To show its charts, values, calendars, to-do lists and cameras',
    },
    icons: {
      ...firstIcons,
      for (final w in offered) w.id: widgetIcon(w.id),
      if (more) _connect: Icons.home_outlined,
    },
  );
  if (id != _connect) return id;
  if (!context.mounted) return null;
  final server = context.read<ServerProvider>(), at = server.address;
  try {
    // It can have been connected elsewhere since
    data.kit = await server.use(at: at, PageKit.load);
    if (!data.kit.homeAssistant) {
      if (!context.mounted) return null;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => const ServerSettingsScreen.homeAssistant(),
        ),
      );
      data.kit = await server.use(at: at, PageKit.load);
    }
  } catch (e) {
    if (context.mounted) say(context, reasonOf(e));
    return null;
  }
  // On to what was wanted, now that it is there
  if (!context.mounted || !data.kit.homeAssistant) return null;
  return pickWidget(
    context,
    data,
    title,
    widgets,
    now: now,
    first: first,
    firstAbout: firstAbout,
    firstIcons: firstIcons,
  );
}
