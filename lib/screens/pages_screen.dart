import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../services/server_client.dart';
import '../services/server_sources.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_preview.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/sheets.dart';
import 'page_editor_screen.dart';
import 'server_widgets_screen.dart';

/// The height of a line of each of [styles], as large as the phone shows text
double _tall(BuildContext context, List<TextStyle?> styles) {
  final scaler = MediaQuery.textScalerOf(context);
  return styles.fold(
    0,
    (sum, s) => sum + (scaler.scale(s!.fontSize!) * (s.height ?? 1.3)).ceil(),
  );
}

enum _Action { edit, duplicate, show, delete }

/// The pages on the server, which all frames share.
class PagesScreen extends StatefulWidget {
  const PagesScreen({super.key, required this.active, this.bottomBar});

  /// Whether it is on screen. Each time it is again the pages are read anew.
  final bool active;
  final Widget? bottomBar;

  @override
  State<PagesScreen> createState() => _PagesScreenState();
}

class _PagesScreenState extends State<PagesScreen> {
  PagesData? _data;
  bool _old = false;
  String? _error;
  int _load = 0;

  /// The server the pages are of
  Uri? _address;

  /// The page being shown on a frame, which takes a while
  int? _showing;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final address = context.watch<ServerProvider>().address;
    if (address == _address) return;
    _address = address;
    _load++;
    _data = null;
    _error = null;
    _old = false;
    if (address != null) _read();
  }

  @override
  void didUpdateWidget(PagesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _read();
  }

  Future<void> _read() async {
    final mine = ++_load;
    PagesData? data;
    String? error;
    try {
      data = await context.read<ServerProvider>().use(
        at: _address,
        PagesData.load,
      );
    } catch (e) {
      error = reasonOf(e);
    }
    if (!mounted || mine != _load) return;
    setState(() {
      _error = error;
      if (error != null) return;
      _old = data == null;
      _data = data;
    });
  }

  Future<void> _use(
    Future<void> Function(ServerClient) change, {
    String? done,
  }) async {
    try {
      await context.read<ServerProvider>().use(at: _address, change);
      if (mounted && done != null) say(context, done);
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
    }
    if (mounted) await _read();
  }

  Future<void> _edit(ServerPage page) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PageEditorScreen(page: page, data: _data!),
      ),
    );
    if (saved == true && mounted) await _read();
  }

  Future<void> _widgets() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const ServerWidgetsScreen()),
    );
    if (mounted) await _read(); // Pages can have others now
  }

  Future<void> _add() async {
    final template = await Navigator.push<ServerPage>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _TemplatesScreen(
          panel: panelsOf(_data!.frames),
          templates: templatesWith(_data!.kit),
        ),
      ),
    );
    if (template != null && mounted) await _edit(template.copyWith(name: ''));
  }

  /// The frames with something for [page], now or from before
  List<ServerFrame> _setUp(ServerPage page) => [
    for (final f in _data!.frames)
      if (f.pageSetups.any((s) => s.page == page.id)) f,
  ];

  Future<void> _show(ServerPage page) async {
    final frames = _setUp(page);
    final id = await pickOne<int>(context, 'Show now on', {
      for (final f in frames) f.id: f.name,
    }, -1);
    if (id == null || !mounted) return;
    final frame = frames.firstWhere((f) => f.id == id);
    setState(() => _showing = page.id);
    await _use(
      (c) => c.showPage(frame, page.id),
      done: '${frame.name} shows the page',
    );
    if (mounted) setState(() => _showing = null);
  }

  Future<void> _do(_Action action, ServerPage page) async {
    switch (action) {
      case _Action.edit:
        return _edit(page);
      case _Action.show:
        return _show(page);
      case _Action.duplicate:
        final name = '${page.name} copy';
        return _use(
          (c) => c.savePage(
            ServerPage(
              name: name.characters.take(60).toString(),
              layout: page.layout,
              items: page.html == null ? page.items : null,
              html: page.html,
              settings: page.settings,
            ),
          ),
        );
      case _Action.delete:
        final yes = await confirm(
          context,
          title: 'Delete “${page.name}”?',
          text: 'What frames have on it is deleted with it.',
          yes: 'Delete',
        );
        if (yes && mounted) await _use((c) => c.deletePage(page));
    }
  }

  Widget _tile(ServerPage page, Map<String, PagePanel> panels) {
    final theme = Theme.of(context);
    final unfinished = [
      for (final f in page.frames)
        if (f.unfinished) f.name,
    ];
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _edit(page),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Center(
                  child: IgnorePointer(
                    child: PagePreview(
                      key: ValueKey(page.id),
                      panel: panels[panelFor(panels, page.frames)]!,
                      page: _data!.kit.offeredOn(page.itself),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 4, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          page.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          page.frames.isEmpty
                              ? 'Not on a frame yet'
                              : 'On ${page.frames.map((f) => f.name).join(', ')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        if (unfinished.isNotEmpty)
                          Text(
                            'Not all set up on ${unfinished.join(', ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_showing == page.id)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    PopupMenuButton<_Action>(
                      tooltip: 'More for ${page.name}',
                      onSelected: (action) => _do(action, page),
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: _Action.edit,
                          child: Text('Edit'),
                        ),
                        if (_setUp(page).isNotEmpty)
                          PopupMenuItem(
                            value: _Action.show,
                            enabled: _showing == null,
                            child: const Text('Show now on…'),
                          ),
                        const PopupMenuItem(
                          value: _Action.duplicate,
                          child: Text('Duplicate'),
                        ),
                        const PopupMenuItem(
                          value: _Action.delete,
                          child: Text('Delete'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    final data = _data, theme = Theme.of(context);
    if (_error case final error? when data == null) {
      return LoadProblem(error, onRetry: _read);
    }
    if (_old) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(oldServerPages, textAlign: TextAlign.center),
        ),
      );
    }
    if (data == null) return const Center(child: CircularProgressIndicator());
    final panels = panelsOf(data.frames);
    final about = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    return RefreshIndicator(
      onRefresh: _read,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            sliver: SliverToBoxAdapter(
              child: Text(
                data.pages.isEmpty
                    ? 'No pages yet. Make one with the date, the weather, your '
                          'calendar, what Home Assistant knows, and photos.'
                    : 'A page is what a frame looks like: photos and widgets, '
                          'and where they go. Choose one as the source of a '
                          'frame. Each frame has its own photos, calendar and '
                          'so on there.',
                style: about,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 480,
                mainAxisExtent:
                    240 +
                    _tall(context, [
                      theme.textTheme.titleMedium,
                      theme.textTheme.bodySmall,
                      if (data.pages.any(
                        (p) => p.frames.any((f) => f.unfinished),
                      ))
                        theme.textTheme.bodySmall,
                    ]),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
              ),
              itemCount: data.pages.length,
              itemBuilder: (_, i) => _tile(data.pages[i], panels),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(
      toolbarHeight: 72,
      title: const Text('Pages'),
      titleTextStyle: Theme.of(context).textTheme.headlineMedium,
      actions: [
        if (_data != null)
          TextButton.icon(
            onPressed: _widgets,
            icon: const Icon(Icons.extension_outlined),
            label: const Text('Widgets'),
          ),
        const SizedBox(width: 8),
      ],
    ),
    body: _body(),
    bottomNavigationBar: widget.bottomBar,
    floatingActionButton: _data == null
        ? null
        : FloatingActionButton.extended(
            heroTag: null,
            onPressed: _add,
            icon: const Icon(Icons.add),
            label: const Text('Add page'),
          ),
  );
}

/// What to start a new page from, as it would look. Pops with it.
class _TemplatesScreen extends StatelessWidget {
  const _TemplatesScreen({required this.panel, required this.templates});

  final Map<String, PagePanel> panel;
  final List<(ServerPage, String)> templates;

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: const Text('Start from')),
    body: GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 480,
        mainAxisExtent:
            212 +
            _tall(context, [
              Theme.of(context).textTheme.titleMedium,
              Theme.of(context).textTheme.bodySmall,
            ]),
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
      ),
      itemCount: templates.length,
      itemBuilder: (context, i) {
        final (page, about) = templates[i];
        final theme = Theme.of(context);
        return Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => Navigator.pop(context, page),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Center(
                      child: IgnorePointer(
                        child: PagePreview(
                          panel: panel.values.first,
                          page: page,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    page.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    about,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
