import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../screens/page_editor_screen.dart';
import '../screens/page_setup_screen.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import 'dialogs.dart';
import 'page_setup.dart';

/// The page a frame or schedule shows, and what it has there, to be changed in
/// place, and the others to look at. Read anew when the frame is.
class PageShown extends StatefulWidget {
  const PageShown({
    super.key,
    required this.frame,
    required this.page,
    this.shown = true,
    required this.setups,
    this.photos,
    this.looked,
    required this.onLook,
    required this.onChange,
    required this.onEdited,
    required this.onShow,
  });

  final ServerFrame frame;
  final int? page;

  /// Whether it shows [page], or did when it last showed one
  final bool shown;

  /// What it has on each page it showed so far
  final Map<int, Spots> setups;

  /// What it shows instead of a page, for the photos on one
  final Map<String, dynamic>? photos;

  /// Another page looked at, as it would be there. Changes to that are told
  /// through [onLook] too: it isn't shown yet.
  final PageOnFrame? looked;
  final ValueChanged<PageOnFrame?> onLook;

  /// Null while it can't be changed
  final ValueChanged<PageChoice>? onChange;

  /// The page itself was changed
  final VoidCallback onEdited;

  /// Shows a photo in its place on the page now, which is saved first if it was
  /// changed. Whether it is as it should be by then.
  final Future<bool> Function(
    ServerPhoto photo,
    int page,
    String item,
    PageChoice? changed,
  )
  onShow;

  @override
  State<PageShown> createState() => _PageShownState();
}

class _PageShownState extends State<PageShown> {
  PagesData? _data;
  bool _old = false;
  String? _error;
  String? _problem;
  int _load = 0;

  /// The settings of those turned off here, to have them back
  final _wasOn = <String, Spot>{};
  final _row = ScrollController();

  @override
  void dispose() {
    _row.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(PageShown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != widget.page) {
      _wasOn.clear();
      _problem = null;
      // To where the one shown goes
      if (_row.hasClients) _row.jumpTo(0);
    }
    // The frame is another object each time it was read: the page may have
    // changed since too
    if (oldWidget.page != widget.page ||
        !identical(oldWidget.frame, widget.frame)) {
      _read();
    }
  }

  Future<void> _read() async {
    final mine = ++_load;
    PagesData? data;
    String? error;
    try {
      data = await context.read<ServerProvider>().use(PagesData.load);
    } catch (e) {
      error = reasonOf(e);
    }
    if (!mounted || mine != _load) return;
    setState(() {
      _error = error;
      _old = error == null && data == null;
      if (error == null) _data = data;
    });
    if (data == null) return;
    final looked = widget.looked, page = data.page(looked?.page.id);
    if (looked != null && page != null && page.id != _shown) {
      // It may have been edited
      widget.onLook(
        _at(page, stillThere(looked.spots, looked.page.items, page.items)),
      );
    } else if (data.page(_shown) != null) {
      if (looked != null) widget.onLook(null);
    } else if (data.page(widget.page) ?? data.pages.firstOrNull
        case final first?) {
      _look(first);
    } else if (looked != null) {
      widget.onLook(null);
    }
  }

  int? get _shown => widget.shown ? widget.page : null;

  PageOnFrame _at(ServerPage page, Spots spots) {
    final shown = _own?.known;
    return PageOnFrame(
      data: _data!,
      frame: widget.frame,
      page: page,
      spots: spots,
      photos: _own?.photosNow ?? widget.photos,
      before: shown == null
          ? null
          : (
              photos: shown.photos ?? widget.photos,
              place: shown.place,
              calendar: shown.calendar,
            ),
    );
  }

  /// The page shown
  PageOnFrame? get _own {
    final page = _data?.page(_shown);
    return page == null
        ? null
        : PageOnFrame(
            data: _data!,
            frame: widget.frame,
            page: page,
            spots: widget.setups[page.id] ?? const {},
          );
  }

  bool get _looking =>
      widget.looked != null &&
      widget.looked!.page.id != _shown &&
      _data?.page(widget.looked!.page.id) != null;

  PageOnFrame? get _setup => _looking
      ? _at(_data!.page(widget.looked!.page.id)!, widget.looked!.spots)
      : _own;

  void _look(ServerPage page) {
    if (page.id == _setup?.page.id) return;
    _wasOn.clear();
    _problem = null;
    if (page.id == _shown) return widget.onLook(null);
    final there = _at(page, const {});
    widget.onLook(
      _at(
        page,
        widget.setups[page.id] ?? _data!.kit.firstSpots(page, there.known),
      ),
    );
  }

  void _change(PageChoice to) => _looking
      ? widget.onLook(_at(_data!.page(to.page)!, to.spots))
      : widget.onChange?.call(to);

  /// Sets up one widget, which can't be done in place.
  Future<void> _open(String pick, {Spots? spots}) async {
    final now = _setup!, looking = _looking;
    final chosen = await Navigator.push<PageChoice>(
      context,
      MaterialPageRoute(
        builder: (_) => PageSetupScreen(
          frame: widget.frame,
          page: now.page.id,
          // As shown here, also without any settings yet
          setups: {...widget.setups, now.page.id: spots ?? now.spots},
          // The same ones, until others are picked
          photos: now.photosNow ?? now.photos,
          known: now.known,
          pick: pick,
          unsaved: spots != null,
          onShow: looking
              ? null
              : (photo, item, changed) async =>
                    mounted &&
                    await widget.onShow(photo, now.page.id, item, changed),
        ),
      ),
    );
    if (chosen != null && mounted) _change(chosen);
  }

  void _turn(PageOnFrame setup, PageItem item, bool on) {
    final spots = setup.turned(item, on, _wasOn);
    final todo = setup.kit.unfinished(setup.page, spots);
    if (todo.any((i) => i.id == item.id)) {
      _open(item.id, spots: spots);
    } else {
      _put(setup, spots);
    }
  }

  void _put(PageOnFrame setup, Spots spots) {
    final todo = setup.kit.unfinished(setup.page, spots);
    if (todo.isNotEmpty && !_looking) {
      // The server takes only what can be shown
      _open(todo.first.id, spots: spots);
    } else {
      _change((page: setup.page.id, spots: spots));
    }
  }

  Future<void> _edit(ServerPage page) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PageEditorScreen(page: page, data: _data!, seenOn: widget.frame.id),
      ),
    );
    if (saved == true && mounted) widget.onEdited();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data, setup = _setup;
    final theme = Theme.of(context);
    if (_error case final error?) return LoadProblem(error, onRetry: _read);
    if (_old) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(oldServerPages, textAlign: TextAlign.center),
        ),
      );
    }
    if (data == null) return const Center(child: CircularProgressIndicator());
    if (setup == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            'No pages yet. Make one under Pages first.',
            textAlign: TextAlign.center,
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return AbsorbPointer(
      absorbing: widget.onChange == null,
      child: Column(
        children: [
          SizedBox(
            height: 52,
            child: ListView(
              controller: _row,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final page in [
                  ...data.pages.where((p) => p.id == widget.page),
                  ...data.pages.where((p) => p.id != widget.page),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(page.name),
                      selected: page.id == setup.page.id,
                      onSelected: (_) => _look(page),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: PageSetupStage(
              steady: true,
              setup: setup,
              onPick: _open,
              problem: _problem,
              onProblem: (problem) => setState(() => _problem = problem),
              options: [
                PageSetupOptions(
                  setup: setup,
                  onTurn: (item, on) => _turn(setup, item, on),
                  onSpots: (spots) => _put(setup, spots),
                  onOpen: (item) => _open(
                    item.id,
                    spots: setup.now(item) == null && !item.open
                        ? setup.turned(item, true, _wasOn)
                        : null,
                  ),
                  onEditPage: () => _edit(setup.page),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
