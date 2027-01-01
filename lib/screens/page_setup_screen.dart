import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import '../widgets/connect_home.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_preview.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import '../widgets/sheets.dart';
import '../widgets/widget_settings.dart';
import 'page_editor_screen.dart';

/// Chooses the page a frame or one of its schedules shows, and what it has on
/// it. Pops with that.
class PageSetupScreen extends StatefulWidget {
  const PageSetupScreen({
    super.key,
    required this.frame,
    this.page,
    this.setups = const {},
    this.photos,
  });

  final ServerFrame frame;
  final int? page;

  /// What it has on each page it showed so far
  final Map<int, Spots> setups;

  /// What it showed until now, for the photos on a page that is new to it
  final Map<String, dynamic>? photos;

  @override
  State<PageSetupScreen> createState() => _PageSetupScreenState();
}

class _PageSetupScreenState extends State<PageSetupScreen> {
  PagesData? _data;
  bool _old = false;
  String? _error;
  late int? _page = widget.page;
  late final _setups = {...widget.setups};

  /// The settings of those turned off since this was opened, to have them back
  final _wasOn = <String, Spot>{};

  /// The ID of the item whose settings are shown
  String? _picked;
  String? _problem;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final data = await context.read<ServerProvider>().use(PagesData.load);
      if (!mounted) return;
      setState(() {
        _old = data == null;
        _data = data;
        if (data == null) return;
        // Deleted since
        if (data.page(_page) == null) _page = null;
        if (_page case final page?) {
          _start(page);
        } else if (data.pages.length == 1) {
          _choose(data.pages.single.id);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  PageKit get _kit => _data!.kit;
  ServerPage? get _shown => _data?.page(_page);
  Spots get _spots => _setups[_page] ?? const {};

  FrameData get _known {
    final data = frameDataOf(
      _data!.frames.where((f) => f.id == widget.frame.id).firstOrNull ??
          widget.frame,
      _data!.frames,
    );
    return (photos: widget.photos, place: data.place, calendar: data.calendar);
  }

  void _start(int page) =>
      _setups[page] ??= _kit.firstSpots(_data!.page(page)!, _known);

  void _choose(int page) {
    _page = page;
    _picked = null;
    _problem = null;
    _wasOn.clear();
    _start(page);
  }

  void _put(String id, Spot spot) => setState(() {
    _setups[_page!] = {..._spots, id: spot};
    _changed = true;
  });

  Future<void> _leave() async {
    if (_picked != null) return setState(() => _picked = null);
    final yes = await confirm(
      context,
      title: 'Discard your changes?',
      text: 'The frame keeps what it has.',
      yes: 'Discard',
    );
    if (yes && mounted) Navigator.pop(context);
  }

  /// Edits the page itself, which other frames can show too.
  Future<void> _editPage(ServerPage page) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PageEditorScreen(page: page, data: _data!, seenOn: widget.frame.id),
      ),
    );
    if (saved != true || !mounted) return;
    try {
      final data = await context.read<ServerProvider>().use(PagesData.load);
      if (!mounted || data == null) return;
      setState(() {
        final now = data.page(page.id), spots = _setups[page.id];
        if (now != null && spots != null) {
          _setups[page.id] = stillThere(spots, page.items, now.items);
          final on = stillThere(_wasOn, page.items, now.items);
          _wasOn
            ..clear()
            ..addAll(on);
        }
        _data = data;
        // Deleted since
        if (data.page(_page) == null) _page = null;
      });
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
    }
  }

  Future<void> _choosePage() async {
    final page = await pickOne(context, 'Page', {
      for (final p in _data!.pages) p.id: p.name,
    }, _page ?? 0);
    if (page != null && page != _page && mounted) {
      setState(() => _choose(page));
    }
  }

  void _turn(PageItem item, bool on) {
    if (!on) {
      final spot = _spots[item.id];
      // Another widget was put there through the API: this leads back to its own
      if (spot?.widget == null || spot?.widget == item.widget) {
        _wasOn[item.id] = spot ?? (widget: null, settings: const {});
      }
      return _put(item.id, (widget: noWidget, settings: const {}));
    }
    final widget = _kit.widget(item.widget);
    final spot =
        _wasOn[item.id] ??
        spotWith(item, item.widget, {
          if (widget != null) ...settingsFor(widget, _known),
          ...item.settings,
        });
    _put(item.id, spot);
    // It can't be shown before that is chosen
    final now = item.copyWith(settings: {...item.settings, ...spot.settings});
    if (_missing(now).isNotEmpty) setState(() => _picked = item.id);
  }

  Set<String> _missing(PageItem item) => {
    for (final s in missingOf(
      _kit.widget(item.widget)?.settings ?? const [],
      item.settings,
    ))
      s.key,
  };

  /// A placeholder is called what the page calls it, whatever is there
  String _title(PageItem item) => !item.open
      ? _kit.nameOf(item.widget)
      : item.label.isEmpty
      ? 'Any widget'
      : item.label;

  /// Puts another widget in a placeholder.
  Future<void> _fill(ServerPage page, PageItem item, String now) async {
    final choices = _kit.choicesFor(
      page,
      item,
      _kit.onPage(page, _spots).items,
    );
    final id = await pickWidget(
      context,
      _data!,
      _title(item),
      choices,
      now: now,
      first: {noWidget: 'Nothing'},
      firstIcons: {noWidget: Icons.block},
    );
    if (id == null || id == now || !mounted) return;
    final widget = _kit.widget(id);
    _put(
      item.id,
      widget == null
          ? (widget: item.widget.isEmpty ? null : noWidget, settings: const {})
          : spotWith(item, id, {
              ...settingsFor(widget, _known),
              if (id == item.widget) ...item.settings,
            }),
    );
  }

  /// Whether there is anything to set up
  bool _opens(PageItem item) =>
      item.open || (_kit.widget(item.widget)?.settings.isNotEmpty ?? false);

  /// Whether [item] is off and of a Home Assistant there isn't
  bool _lacksHome(ServerPage page, PageItem item) {
    final own = _kit.widget(item.widget);
    return !item.open &&
        own != null &&
        !_kit.offers(own) &&
        _kit.onSpot(page, item, _spots[item.id]) == null;
  }

  Widget _row(ServerPage page, PageItem item) {
    final now = _kit.onSpot(page, item, _spots[item.id]);
    final widget = now == null ? null : _kit.widget(now.widget);
    final missing = now == null ? const <String>{} : _missing(now);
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
            _kit.nameOf(now.widget),
            itemAbout(now),
          ].where((t) => t.isNotEmpty).join(': ');
    final error = todo == null ? null : Theme.of(context).colorScheme.error;
    final there = now ?? item, name = _title(there);
    final empty = item.open && (now?.widget ?? '').isEmpty;
    final opens = _opens(there);
    return ListTile(
      leading: Opacity(
        opacity: now == null && !item.open ? 0.5 : 1,
        child: Icon(empty ? Icons.add_box_outlined : widgetIcon(there.widget)),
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
                onChanged: (on) => _turn(item, on),
              ),
            ),
          SizedBox(
            width: 24,
            child: opens ? const Icon(Icons.chevron_right) : null,
          ),
        ],
      ),
      onTap: now != null && !opens
          ? null
          : () {
              if (now == null && !item.open) _turn(item, true);
              if (opens) setState(() => _picked = item.id);
            },
    );
  }

  List<Widget> _options(ServerPage page) {
    final own = page.items.where((i) => i.id == _picked).firstOrNull;
    if (own == null) {
      return [
        SettingsGroup(
          children: [
            ListTile(
              title: const Text('Page'),
              subtitle: Text(page.name),
              trailing: const Icon(Icons.chevron_right),
              onTap: _choosePage,
            ),
          ],
        ),
        SettingsGroup(
          title: 'Widgets on this frame',
          children: [
            for (final item in page.items)
              if (!_lacksHome(page, item)) _row(page, item),
          ],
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
              onTap: () => _editPage(page),
            ),
          ],
        ),
      ];
    }
    final now = _kit.onSpot(page, own, _spots[own.id]);
    final widget = now == null ? null : _kit.widget(now.widget);
    return [
      if (own.open)
        SettingsGroup(
          children: [
            ListTile(
              title: const Text('Show'),
              subtitle: Text(widget?.name ?? 'Nothing'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _fill(
                page,
                own,
                // Also one that is gone, which Nothing can take the place of
                (now?.widget ?? '').isEmpty ? noWidget : now!.widget,
              ),
            ),
          ],
        )
      else if (own.zone != 'photo')
        SettingsGroup(
          children: [
            SwitchListTile(
              title: const Text('Show on this frame'),
              value: now != null,
              onChanged: (on) => _turn(own, on),
            ),
          ],
        ),
      if (now != null && widget != null && widget.settings.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: WidgetSettingsFields(
            key: ValueKey('${own.id} ${now.widget}'),
            settings: widget.settings,
            values: now.settings,
            missing: _missing(now),
            onChanged: (settings) =>
                _put(own.id, spotWith(own, now.widget, settings)),
          ),
        ),
    ];
  }

  Widget _body() {
    final data = _data, page = _shown;
    final theme = Theme.of(context);
    if (_error case final error?) return LoadProblem(error, onRetry: _load);
    if (_old || (data != null && data.pages.isEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _old ? oldServerPages : 'No pages yet. Make one under Pages first.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (data == null) return const Center(child: CircularProgressIndicator());
    if (page == null) {
      return ListView(
        children: [
          for (final p in data.pages)
            ListTile(
              title: Text(p.name),
              subtitle: Text(pageLayouts[p.layout] ?? p.layout),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _choose(p.id)),
            ),
        ],
      );
    }
    final shown = _kit.onPage(page, _spots);
    return PageStage(
      preview: PagePreview(
        panel: panelOf(widget.frame) ?? panelsOf(const []).values.first,
        page: shown,
        picked: _picked,
        onPick: (id) => setState(() => _picked = id),
        // The picture may still be of the page before
        canPick: (item) {
          final own = page.items.where((i) => i.id == item.id).firstOrNull;
          final now = own == null
              ? null
              : _kit.onSpot(page, own, _spots[own.id]);
          return now != null && _opens(now) || (own?.open ?? false);
        },
        nameOf: _title,
        onProblem: (problem) => setState(() => _problem = problem),
      ),
      note: _problem == null && _kit.unfinished(page, _spots).isEmpty
          ? null
          : Text(
              _problem ?? 'With examples where something is still to be chosen',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: _problem == null
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.error,
              ),
            ),
      options: ListView(
        key: ValueKey((_page, _picked)),
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: _options(page),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _shown;
    final own = page?.items.where((i) => i.id == _picked).firstOrNull;
    return PopScope(
      canPop: _picked == null && !_changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: Text(
            own == null
                ? 'Page'
                : _title(_kit.onSpot(page!, own, _spots[own.id]) ?? own),
          ),
          actions: [
            TextButton(
              onPressed:
                  page == null || _kit.unfinished(page, _spots).isNotEmpty
                  ? null
                  : () => Navigator.pop<PageChoice>(context, (
                      page: page.id,
                      spots: _spots,
                    )),
              child: const Text('Done'),
            ),
          ],
        ),
        body: _body(),
      ),
    );
  }
}
