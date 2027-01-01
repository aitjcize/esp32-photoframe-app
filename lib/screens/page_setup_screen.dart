import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_preview.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import '../widgets/sheets.dart';
import '../widgets/widget_settings.dart';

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

  Future<void> _choosePage() async {
    final page = await pickOne(context, 'Page', {
      for (final p in _data!.pages) p.id: p.name,
    }, _page ?? 0);
    if (page != null && page != _page && mounted) {
      setState(() => _choose(page));
    }
  }

  Future<void> _chooseWidget(PageItem own, PageItem? now) async {
    final id = await pickOne(context, 'Shows', {
      for (final w in _kit.widgetsForSpot(_shown!, own, _spots)) w.id: w.name,
      noWidget: 'Nothing',
    }, now?.widget ?? noWidget);
    if (id == null || id == (now?.widget ?? noWidget) || !mounted) return;
    if (id == noWidget) {
      return _put(own.id, (widget: noWidget, settings: const {}));
    }
    final start = settingsFor(_kit.widget(id)!, _known);
    _put(
      own.id,
      spotWith(own, id, id == own.widget ? {...start, ...own.settings} : start),
    );
  }

  Set<String> _missing(PageItem item) => {
    for (final s in missingOf(
      _kit.widget(item.widget)?.settings ?? const [],
      item.settings,
    ))
      s.key,
  };

  Widget _row(ServerPage page, PageItem item) {
    final now = _kit.onSpot(page, item, _spots[item.id]);
    final widget = now == null ? null : _kit.widget(now.widget);
    final missing = now == null ? const <String>{} : _missing(now);
    final todo = widget?.settings
        .where((s) => missing.contains(s.key))
        .firstOrNull;
    final about = now == null
        ? 'Not shown'
        : todo != null
        ? '${todo.label}: to be chosen'
        : itemAbout(now);
    final error = todo == null ? null : Theme.of(context).colorScheme.error;
    return ListTile(
      leading: Icon(now == null ? Icons.remove : widgetIcon(now.widget)),
      title: Text(_kit.nameOf((now ?? item).widget)),
      subtitle: about.isEmpty
          ? null
          : Text(about, maxLines: 1, overflow: TextOverflow.ellipsis),
      textColor: error,
      iconColor: error,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => setState(() => _picked = item.id),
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
          title: 'On this frame',
          children: [for (final item in page.items) _row(page, item)],
        ),
      ];
    }
    final now = _kit.onSpot(page, own, _spots[own.id]);
    final widget = now == null ? null : _kit.widget(now.widget);
    return [
      if (own.zone != 'photo')
        SettingsGroup(
          children: [
            ListTile(
              title: const Text('Shows'),
              subtitle: Text(now == null ? 'Nothing' : _kit.nameOf(now.widget)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _chooseWidget(own, now),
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
        onPick: (id) {
          // The picture may still be of the page before
          if (page.items.any((i) => i.id == id)) setState(() => _picked = id);
        },
        nameOf: (item) => _kit.nameOf(item.widget),
        onProblem: (problem) => setState(() => _problem = problem),
      ),
      note: Text(
        _problem ??
            (_kit.unfinished(page, _spots).isNotEmpty
                ? 'With examples where something is still to be chosen'
                : 'What is chosen here is for this frame only'),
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
    final now = own == null ? null : _kit.onSpot(page!, own, _spots[own.id]);
    return PopScope(
      canPop: _picked == null && !_changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: Text(own == null ? 'Page' : _kit.nameOf((now ?? own).widget)),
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
