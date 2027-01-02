import 'package:flutter/material.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../services/pages.dart';
import 'page_preview.dart';
import 'settings_group.dart';
import 'widget_settings.dart';

/// A page as a frame or one of its schedules has it.
class PageOnFrame {
  const PageOnFrame({
    required this.data,
    required this.frame,
    required this.page,
    required this.spots,
    this.photos,
    this.before,
  });

  final PagesData data;
  final ServerFrame frame;
  final ServerPage page;
  final Spots spots;

  /// For a photo that is new to it
  final Map<String, dynamic>? photos;

  /// What was on the pages looked at before this one
  final FrameData? before;

  PageKit get kit => data.kit;
  PagePanel get panel => panelOf(frame) ?? panelsOf(const []).values.first;
  ServerPage get shown => kit.onPage(page, spots);

  /// What can't be shown yet
  List<PageItem> get unfinished => kit.unfinished(page, spots);

  PageItem? itemOf(String? id) =>
      page.items.where((i) => i.id == id).firstOrNull;

  /// [item] as it is there, null if it is off
  PageItem? now(PageItem item) => kit.onSpot(page, item, spots[item.id]);

  /// What a widget that is new to the frame starts with, also on another page:
  /// what it shows already
  FrameData get known {
    final first = before ?? frameDataFor(data, frame, photos);
    return (
      photos: _now('photos', ready: true) ?? first.photos,
      place: _now('place', ready: true) ?? first.place,
      calendar: _now('calendar', ready: true) ?? first.calendar,
    );
  }

  Set<String> missing(PageItem item) => {
    for (final s in missingOf(
      kit.widget(item.widget)?.settings ?? const [],
      item.settings,
    ))
      s.key,
  };

  /// A placeholder is called what the page calls it, whatever is there
  String title(PageItem item) => !item.open
      ? kit.nameOf(item.widget)
      : item.label.isEmpty
      ? 'Any widget'
      : item.label;

  /// Whether there is anything to set up
  bool opens(PageItem item) =>
      item.open || kit.settingsOf(item, page.layout).isNotEmpty;

  /// Whether [item] is off and of a Home Assistant there isn't
  bool _lacksHome(PageItem item) {
    final own = kit.widget(item.widget);
    return !item.open && own != null && !kit.offers(own) && now(item) == null;
  }

  List<PageItem> get listed => [
    for (final item in page.items)
      if (!_lacksHome(item)) item,
  ];

  /// The spots with [item] on or off. [wasOn] keeps the settings of those
  /// turned off, to have them back.
  Spots turned(PageItem item, bool on, Map<String, Spot> wasOn) {
    final spot = spots[item.id];
    if (!on) {
      // Another widget was put there through the API: this leads back to its own
      if (spot?.widget == null || spot?.widget == item.widget) {
        wasOn[item.id] = spot ?? (widget: null, settings: const {});
      }
      return {...spots, item.id: (widget: noWidget, settings: const {})};
    }
    final widget = kit.widget(item.widget);
    return {
      ...spots,
      item.id:
          wasOn[item.id] ??
          spotWith(item, item.widget, {
            if (widget != null) ...settingsFor(widget, known),
            ...item.settings,
          }),
    };
  }

  /// Where the photos on it are from, if it has any
  Map<String, dynamic>? get photosNow => _now('photos');

  /// The first setting of this [type] on it that is chosen, if [ready] also
  /// with all it needs
  Map<String, dynamic>? _now(String type, {bool ready = false}) {
    for (final item in shown.items) {
      for (final s in kit.widget(item.widget)?.settings ?? const []) {
        if (s.type != type) continue;
        if (ready && missingOf([s], item.settings).isNotEmpty) continue;
        if (item.settings[s.key] case final Map<String, dynamic> chosen
            when type != 'photos' ||
                (chosen['source'] as String? ?? '').isNotEmpty) {
          return chosen;
        }
      }
    }
    return null;
  }
}

FrameData frameDataFor(
  PagesData data,
  ServerFrame frame,
  Map<String, dynamic>? photos,
) {
  final known = frameDataOf(
    data.frames.where((f) => f.id == frame.id).firstOrNull ?? frame,
    data.frames,
  );
  return (photos: photos, place: known.place, calendar: known.calendar);
}

/// The picture of a page as a frame has it, beside or above its [options].
class PageSetupStage extends StatelessWidget {
  const PageSetupStage({
    super.key,
    required this.setup,
    this.picked,
    required this.onPick,
    required this.problem,
    required this.onProblem,
    required this.options,
    this.photos,
    this.steady = false,
  });

  final PageOnFrame setup;
  final String? picked;
  final ValueChanged<String> onPick;
  final String? problem;
  final ValueChanged<String?> onProblem;
  final List<Widget> options;

  /// Below those, as a sliver
  final Widget? photos;

  /// Whether the picture is as large however little room there is now
  final bool steady;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = PagePreview(
      panel: setup.panel,
      page: setup.shown,
      picked: picked,
      onPick: onPick,
      // The picture may still be of the page before
      canPick: (item) {
        final own = setup.itemOf(item.id);
        final now = own == null ? null : setup.now(own);
        return now != null && setup.opens(now) || (own?.open ?? false);
      },
      nameOf: setup.title,
      onProblem: onProblem,
    );
    final note = problem == null && setup.unfinished.isEmpty
        ? null
        : Text(
            problem ?? 'With examples where something is still to be chosen',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: problem == null
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.error,
            ),
          );
    final key = ValueKey((setup.page.id, picked));
    final slivers = [
      SliverPadding(
        padding: EdgeInsets.only(top: 4, bottom: photos == null ? 32 : 0),
        sliver: SliverList.list(children: options),
      ),
      ?photos,
    ];
    return steady
        ? PageStage(
            preview: preview,
            note: note,
            slivers: slivers,
            scrollKey: key,
          )
        : PageStage.above(
            preview: preview,
            note: note,
            options: CustomScrollView(key: key, slivers: slivers),
          );
  }
}

/// Which page it is, and what of it the frame has.
class PageSetupOptions extends StatelessWidget {
  const PageSetupOptions({
    super.key,
    required this.setup,
    this.onChoosePage,
    required this.onTurn,
    required this.onSpots,
    required this.onOpen,
    required this.onEditPage,
  });

  final PageOnFrame setup;

  /// Null where the pages are beside this
  final VoidCallback? onChoosePage;
  final void Function(PageItem item, bool on) onTurn;

  /// For other settings of the page itself
  final ValueChanged<Spots> onSpots;
  final ValueChanged<PageItem> onOpen;
  final VoidCallback onEditPage;

  Widget _row(BuildContext context, PageItem item) {
    final now = setup.now(item);
    final widget = now == null ? null : setup.kit.widget(now.widget);
    final missing = now == null ? const <String>{} : setup.missing(now);
    final todo = widget?.settings
        .where((s) => missing.contains(s.key))
        .firstOrNull;
    final about = now == null
        ? (item.open ? 'Nothing' : 'Not shown')
        : todo != null
        ? '${todo.label}: to be chosen'
        : !item.open
        ? itemAbout(now)
        : now.widget.isEmpty
        ? 'Nothing yet'
        : [
            setup.kit.nameOf(now.widget),
            itemAbout(now),
          ].where((t) => t.isNotEmpty).join(': ');
    final error = todo == null ? null : Theme.of(context).colorScheme.error;
    final there = now ?? item, name = setup.title(there);
    final empty = item.open && (now?.widget ?? '').isEmpty;
    final opens = setup.opens(there);
    return ListTile(
      leading: Opacity(
        opacity: now == null && !item.open ? 0.5 : 1,
        child: Icon(
          empty
              ? Icons.add_box_outlined
              : widgetIcon(setup.kit.widget(there.widget)),
        ),
      ),
      title: Text(name),
      subtitle: about.isEmpty
          ? null
          : Text(about, maxLines: 1, overflow: TextOverflow.ellipsis),
      textColor: error,
      iconColor: error,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (item.zone != 'photo' && !item.open)
            Semantics(
              label: 'Show $name',
              child: Switch(
                value: now != null,
                onChanged: (on) => onTurn(item, on),
              ),
            ),
          SizedBox(
            width: 24,
            child: opens ? const Icon(Icons.chevron_right) : null,
          ),
        ],
      ),
      onTap: now == null && !item.open
          ? (opens ? () => onOpen(item) : () => onTurn(item, true))
          : opens
          ? () => onOpen(item)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (onChoosePage != null)
        SettingsGroup(
          children: [
            ListTile(
              title: const Text('Page'),
              subtitle: Text(setup.page.name),
              trailing: const Icon(Icons.chevron_right),
              onTap: onChoosePage,
            ),
          ],
        ),
      if (setup.kit.formOf(setup.page) case final form when form.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: WidgetSettingsFields(
            key: ValueKey(setup.page.id),
            settings: form,
            values: setup.kit.pageSettings(setup.page, setup.spots),
            onChanged: (settings) => onSpots(
              setup.kit.withPageSettings(setup.page, setup.spots, settings),
            ),
          ),
        ),
      SettingsGroup(
        title: 'Widgets on this frame',
        children: [for (final item in setup.listed) _row(context, item)],
      ),
      SettingsGroup(
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Edit page'),
            subtitle: const Text(
              'Add, swap or move widgets, for every frame with this page',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onEditPage,
          ),
        ],
      ),
    ],
  );
}
