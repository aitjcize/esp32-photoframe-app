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
import 'sheets.dart';

/// The page a frame or schedule shows, and what it has there, to be changed in
/// place. Read anew when the frame is.
class PageShown extends StatefulWidget {
  const PageShown({
    super.key,
    required this.frame,
    required this.page,
    required this.setups,
    required this.onChange,
    required this.onEdited,
    required this.onShow,
  });

  final ServerFrame frame;
  final int? page;

  /// What it has on each page it showed so far
  final Map<int, Spots> setups;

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
  }

  PageOnFrame? get _setup {
    final page = _data?.page(widget.page);
    return page == null
        ? null
        : PageOnFrame(
            data: _data!,
            frame: widget.frame,
            page: page,
            spots: widget.setups[page.id] ?? const {},
          );
  }

  /// Sets up what can't be changed in place: one widget, or a page that is new
  /// to the frame.
  Future<void> _open({int? page, Spots? spots, String? pick}) async {
    final now = _setup;
    final chosen = await Navigator.push<PageChoice>(
      context,
      MaterialPageRoute(
        builder: (_) => PageSetupScreen(
          frame: widget.frame,
          page: page ?? widget.page,
          setups: {
            ...widget.setups,
            // As shown here, also without any settings yet
            if (page == null && now != null) now.page.id: spots ?? now.spots,
          },
          // The same ones, until others are picked
          photos: now?.photosNow,
          pick: pick,
          unsaved: spots != null,
          onShow: page != null || now == null
              ? null
              : (photo, item, changed) async =>
                    mounted &&
                    await widget.onShow(photo, now.page.id, item, changed),
        ),
      ),
    );
    if (chosen != null && mounted) widget.onChange?.call(chosen);
  }

  Future<void> _choosePage() async {
    final data = _data!;
    final id = await pickOne(context, 'Page', {
      for (final p in data.pages) p.id: p.name,
    }, widget.page ?? 0);
    if (id == null || id == widget.page || !mounted) return;
    final page = data.page(id)!, spots = widget.setups[id];
    if (spots == null || data.kit.unfinished(page, spots).isNotEmpty) {
      return _open(page: id);
    }
    widget.onChange?.call((page: id, spots: spots));
  }

  void _turn(PageOnFrame setup, PageItem item, bool on) {
    final spots = setup.turned(item, on, _wasOn);
    final todo = setup.kit.unfinished(setup.page, spots);
    // The server takes only what can be shown
    if (todo.isNotEmpty) {
      final pick = todo.any((i) => i.id == item.id) ? item.id : todo.first.id;
      _open(spots: spots, pick: pick);
      return;
    }
    widget.onChange?.call((page: setup.page.id, spots: spots));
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
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            spacing: 16,
            children: [
              Text(
                'No page is chosen yet.',
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
              FilledButton.tonal(
                onPressed: widget.onChange == null ? null : _open,
                child: const Text('Choose a page'),
              ),
            ],
          ),
        ),
      );
    }
    return AbsorbPointer(
      absorbing: widget.onChange == null,
      child: PageSetupStage(
        setup: setup,
        onPick: (id) => _open(pick: id),
        problem: _problem,
        onProblem: (problem) => setState(() => _problem = problem),
        options: [
          PageSetupOptions(
            setup: setup,
            onChoosePage: _choosePage,
            onTurn: (item, on) => _turn(setup, item, on),
            onOpen: (item) => setup.now(item) == null && !item.open
                ? _open(spots: setup.turned(item, true, _wasOn), pick: item.id)
                : _open(pick: item.id),
            onEditPage: () => _edit(setup.page),
          ),
        ],
      ),
    );
  }
}
