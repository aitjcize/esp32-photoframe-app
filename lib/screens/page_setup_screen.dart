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
import '../widgets/page_setup.dart';
import '../widgets/settings_group.dart';
import '../widgets/sheets.dart';
import '../widgets/source_photos.dart';
import '../widgets/widget_settings.dart';
import 'page_editor_screen.dart';

typedef ShowPhoto =
    Future<bool> Function(ServerPhoto photo, String item, PageChoice? changed);

/// Chooses the page a frame or one of its schedules shows, and what it has on
/// it. Pops with that.
class PageSetupScreen extends StatefulWidget {
  const PageSetupScreen({
    super.key,
    required this.frame,
    this.page,
    this.setups = const {},
    this.photos,
    this.known,
    this.pick,
    this.unsaved = false,
    this.onShow,
  });

  final ServerFrame frame;
  final int? page;

  /// What it has on each page it showed so far
  final Map<int, Spots> setups;

  /// What it showed until now, for the photos on a page that is new to it
  final Map<String, dynamic>? photos;

  /// What was on the page it showed until now, if it was one
  final FrameData? known;

  /// The ID of the one item to set up, instead of the whole page
  final String? pick;

  /// Whether the frame doesn't have the page like this yet
  final bool unsaved;

  /// Shows a photo as an item of the page right away, with the page as it is
  /// set up now if that was changed. Whether that was saved. Null if the frame
  /// doesn't show the page.
  final ShowPhoto? onShow;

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
  late String? _picked = widget.pick;
  String? _problem;
  bool _changed = false;
  late bool _unsaved = widget.unsaved;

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

  PageOnFrame get _setup => PageOnFrame(
    data: _data!,
    frame: widget.frame,
    page: _shown!,
    spots: _spots,
    photos: widget.photos,
    before: _known,
  );

  /// What a page that is new to the frame starts with: what was on those
  /// before it here
  late FrameData? _known = widget.known;

  void _start(int page) => _setups[page] ??= _kit.firstSpots(
    _data!.page(page)!,
    _known ?? frameDataFor(_data!, widget.frame, widget.photos),
  );

  void _choose(int page) {
    if (_shown != null) {
      final now = _setup.known;
      _known = (
        // What the schedule showed without a page goes first
        photos: widget.photos ?? now.photos,
        place: now.place,
        calendar: now.calendar,
      );
    }
    _page = page;
    _picked = null;
    _problem = null;
    _wasOn.clear();
    _start(page);
  }

  void _put(String id, Spot spot) => _set({..._spots, id: spot});
  void _set(Spots spots) => setState(() {
    _setups[_page!] = spots;
    _changed = true;
  });

  Future<void> _leave() async {
    if (_picked != null && widget.pick == null) {
      return setState(() => _picked = null);
    }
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
    _set(_setup.turned(item, on, _wasOn));
    // It can't be shown before that is chosen
    final now = _setup.now(item);
    if (on && now != null && _setup.missing(now).isNotEmpty) {
      setState(() => _picked = item.id);
    }
  }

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
      _setup.title(item),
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
              ...settingsFor(widget, _setup.known),
              if (id == item.widget) ...item.settings,
            }),
    );
  }

  List<Widget> _options(ServerPage page) {
    final setup = _setup, own = setup.itemOf(_picked);
    if (own == null) {
      return [
        PageSetupOptions(
          setup: setup,
          onChoosePage: _choosePage,
          onTurn: _turn,
          onSpots: _set,
          onOpen: (item) {
            if (setup.now(item) == null && !item.open) _turn(item, true);
            setState(() => _picked = item.id);
          },
          onEditPage: () => _editPage(page),
        ),
      ];
    }
    final now = setup.now(own);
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
      if (now != null && _kit.settingsOf(now, _setup.page.layout).isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: WidgetSettingsFields(
            key: ValueKey('${own.id} ${now.widget}'),
            settings: _kit.settingsOf(now, _setup.page.layout),
            values: now.settings,
            missing: setup.missing(now),
            onChanged: (settings) =>
                _put(own.id, spotWith(own, now.widget, settings)),
          ),
        ),
    ];
  }

  /// The photos the one set up can have, to show one now.
  Widget? _photos() {
    final own = _setup.itemOf(_picked),
        now = own == null ? null : _setup.now(own);
    if (widget.onShow == null || _page != widget.page || now == null) {
      return null;
    }
    final photos = now.settings['photos'];
    if (now.widget != PageWidget.photo ||
        photos is! Map<String, dynamic> ||
        !SourcePhotos.has(photos)) {
      return null;
    }
    return SourcePhotos(
      photos: photos,
      onPage: (photo) => PagePreview(
        panel: _setup.panel,
        page: _setup.shown,
        chosen: (image: photo.id, item: own!.id),
      ),
      onShow: (photo) async {
        final todo = _setup.unfinished, spots = _spots;
        if (todo.isNotEmpty) {
          return say(
            context,
            'Not finished yet: ${todo.map(_setup.title).join(', ')}',
          );
        }
        final saved = await widget.onShow!(
          photo,
          own!.id,
          _changed || _unsaved ? (page: _page!, spots: spots) : null,
        );
        // Not if it was changed again meanwhile
        if (!saved || !mounted || !identical(spots, _spots)) return;
        setState(() => _changed = _unsaved = false);
      },
    );
  }

  Widget _body() {
    final data = _data, page = _shown;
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
    return PageSetupStage(
      setup: _setup,
      picked: _picked,
      onPick: (id) => setState(() => _picked = id),
      problem: _problem,
      onProblem: (problem) => setState(() => _problem = problem),
      options: _options(page),
      photos: _photos(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _shown;
    final setup = page == null ? null : _setup;
    final own = setup?.itemOf(_picked);
    final todo = setup?.unfinished ?? const [];
    // Set up alone, with something left to do elsewhere on the page
    final next =
        widget.pick != null &&
            own != null &&
            todo.isNotEmpty &&
            !todo.any((i) => i.id == own.id)
        ? todo.first.id
        : null;
    return PopScope(
      canPop: (_picked == null || widget.pick != null) && !_changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: Text(
            own == null ? 'Page' : setup!.title(setup.now(own) ?? own),
          ),
          actions: [
            TextButton(
              onPressed: next != null
                  ? () => setState(() => _picked = next)
                  : page == null || todo.isNotEmpty
                  ? null
                  : () => Navigator.pop<PageChoice>(context, (
                      page: page.id,
                      spots: _spots,
                    )),
              child: Text(next != null ? 'Next' : 'Done'),
            ),
          ],
        ),
        body: _body(),
      ),
    );
  }
}
