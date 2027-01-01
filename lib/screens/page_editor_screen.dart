import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../widgets/arrangeable.dart';
import '../widgets/connect_home.dart';
import '../widgets/dialogs.dart';
import '../widgets/open_in_browser.dart';
import '../widgets/page_preview.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import '../widgets/sheets.dart';
import '../widgets/widget_settings.dart';

final _guide = Uri.parse(
  'https://github.com/aitjcize/esp32-photoframe-server/blob/main/skills/photoframe-pages/PAGE_HTML.md',
);

/// Tells two of the same widget on a page apart.
class _Placed {
  const _Placed(this.key, this.item);

  final int key;
  final PageItem item;
}

/// A page, edited on a preview of it: a tap on a widget opens its settings.
/// Pops with true once it is saved.
class PageEditorScreen extends StatefulWidget {
  const PageEditorScreen({
    super.key,
    required this.page,
    required this.data,
    this.seenOn,
  });

  final ServerPage page;
  final PagesData data;

  /// The ID of the frame to look at it on first
  final int? seenOn;

  @override
  State<PageEditorScreen> createState() => _PageEditorScreenState();
}

class _PageEditorScreenState extends State<PageEditorScreen> {
  late final _server = context.read<ServerProvider>();
  late final _address = _server.address;
  PageKit get _kit => widget.data.kit;
  late final _panels = panelsOf(widget.data.frames);
  late final _names = {
    for (final key in _panels.keys)
      key: switch (key) {
        'landscape' => 'Any landscape frame',
        'portrait' => 'Any portrait frame',
        _ => widget.data.frames.firstWhere((f) => '${f.id}' == key).name,
      },
  };
  late String _panel = _panels.containsKey('${widget.seenOn}')
      ? '${widget.seenOn}'
      : panelFor(_panels, widget.page.frames);
  late final _name = TextEditingController(text: widget.page.name);
  int _keys = 0;
  late String _layout = widget.page.layout;
  late List<_Placed> _items = [for (final i in widget.page.items) _place(i)];

  /// What to fit to another layout: the page as it was last edited, so going
  /// through the layouts loses nothing
  late (String, List<_Placed>) _edited = (_layout, _items);
  late final _html = TextEditingController(text: widget.page.html);
  final _htmlFocus = FocusNode();

  /// The layout before the page was made HTML, until that is saved
  String? _asLayout;
  bool _turning = false;

  /// Before anything was written in it
  String _turnedInto = '';

  /// What the preview was last drawn of, if that is HTML
  List<PageItem> _inPage = const [], _unseen = const [];

  /// Those that have too little space
  List<PageItem> _cut = const [];
  int? _picked;
  List<PageItem> _lost = const [];
  bool _tried = false;
  bool _saving = false;
  bool _changed = false;
  String? _problem;

  _Placed _place(PageItem item) => _Placed(++_keys, item);

  @override
  void dispose() {
    _name.dispose();
    _html.dispose();
    _htmlFocus.dispose();
    super.dispose();
  }

  /// Those the server still has: it would refuse the others.
  List<_Placed> get _known => [
    for (final one in _items)
      if (_kit.widget(one.item.widget) != null) one,
  ];

  _Placed? get _current => _items.where((i) => i.key == _picked).firstOrNull;

  String _nameOf(PageItem item) => item.widget.isNotEmpty
      ? _kit.nameOf(item.widget)
      : item.label.isEmpty
      ? 'the placeholder'
      : item.label;

  bool get _inHtml => _layout == ServerPage.ownHtml;

  /// The page as it is now, its items with IDs for the preview if [keyed].
  ServerPage _draft({bool keyed = false}) => _inHtml
      ? ServerPage(layout: _layout, html: _html.text)
      : ServerPage(
          layout: _layout,
          items: [
            for (final one in _known)
              keyed ? one.item.copyWith(id: '${one.key}') : one.item,
          ],
        );

  bool _canMove(String from, String to) {
    final a = _placed(from), b = _placed(to);
    return a != null && b != null && a != b && a.item.zone == b.item.zone;
  }

  _Placed? _placed(String id) =>
      _items.where((i) => '${i.key}' == id).firstOrNull;

  void _move(String from, String to) {
    if (!_canMove(from, to)) return; // One can be gone by now
    final a = _items.indexOf(_placed(from)!), b = _items.indexOf(_placed(to)!);
    _set(moveTo(_items, a, b));
  }

  Future<void> _backToLayout() async {
    if (_html.text != _turnedInto &&
        !await confirm(
          context,
          title: 'Go back to the widgets?',
          text:
              'Your changes to the HTML will be lost, because HTML can’t be '
              'turned back into widgets. To keep them, save the page as HTML.',
          yes: 'Go back',
        )) {
      return;
    }
    if (!mounted || _asLayout == null) return;
    setState(() {
      _layout = _asLayout!;
      _asLayout = null;
    });
  }

  Future<void> _toHtml() async {
    setState(() => _turning = true);
    try {
      final page = _draft();
      final html = await _server.use(at: _address, (c) => c.pageAsHtml(page));
      if (!mounted) return;
      setState(() {
        _asLayout = _layout;
        _layout = ServerPage.ownHtml;
        _picked = null;
        _html.text = _turnedInto = html;
        _lost = const [];
        _changed = true;
      });
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
    } finally {
      if (mounted) setState(() => _turning = false);
    }
  }

  /// Selects in the HTML what was tapped in the preview.
  void _find(String id) {
    final at = tagAt(_html.text, _inPage.indexWhere((i) => i.id == id));
    if (at == null) return;
    _htmlFocus.requestFocus();
    _html.selection = TextSelection(baseOffset: at.$1, extentOffset: at.$2);
  }

  Future<void> _insert() async {
    final at = _html.selection, text = _html.text;
    final id = await pickWidget(
      context,
      widget.data,
      'Insert',
      _kit.widgets,
      now: noWidget,
      first: {'': 'Placeholder'},
      firstAbout: {'': 'Each frame with the page chooses what is there'},
      firstIcons: {'': Icons.add_box_outlined},
    );
    if (id == null || !mounted) return;
    final tag = tagFor(_kit.widget(id));
    final start = at.isValid ? at.start : text.length;
    setState(() {
      _html.value = TextEditingValue(
        text: text.replaceRange(start, at.isValid ? at.end : start, tag),
        selection: TextSelection.collapsed(offset: start + tag.length),
      );
      _changed = true;
    });
    _htmlFocus.requestFocus();
  }

  Set<String> _missing(PageItem item) => {
    for (final s in missingOf(
      _kit.widget(item.widget)?.look ?? const [],
      item.settings,
    ))
      s.key,
  };

  void _set(List<_Placed> items) => setState(() {
    _items = items;
    _edited = (_layout, items);
    _lost = const [];
    _changed = true;
  });

  void _change(PageItem item) => _set([
    for (final one in _items) one.key == _picked ? _Placed(one.key, item) : one,
  ]);

  void _setLayout(String layout) {
    final (was, items) = _edited;
    final fitted = layout == was
        ? (items: items, lost: const <_Placed>[])
        : _kit.fitTo<_Placed>(
            layout,
            items,
            of: (one) => one.item,
            copy: (one, item) =>
                one == null ? _place(item) : _Placed(one.key, item),
          );
    setState(() {
      _layout = layout;
      _items = fitted.items;
      _lost = [for (final one in fitted.lost) one.item];
      _changed = true;
    });
  }

  Future<void> _add() async {
    final choices = _kit.addable(_layout, [for (final i in _items) i.item]);
    final id = await pickWidget(context, widget.data, 'Add widget', [
      for (final (w, _) in choices) w,
    ]);
    if (id == null || !mounted) return;
    final (added, zone) = choices.firstWhere((c) => c.$1.id == id);
    final placed = _place(
      PageItem(zone: zone, widget: id, settings: added.defaults),
    );
    _set([..._items, placed]);
    setState(() => _picked = placed.key);
  }

  Future<void> _save() async {
    final unfinished = [
      if (!_inHtml)
        for (final one in _items)
          if (_missing(one.item).isNotEmpty) one,
    ];
    setState(() {
      _tried = true;
      if (unfinished.isNotEmpty) {
        _picked = unfinished.first.key;
      } else if (_name.text.trim().isEmpty) {
        _picked = null;
      }
    });
    if (unfinished.isNotEmpty) {
      return say(
        context,
        'Not finished: '
        '${unfinished.map((u) => _kit.nameOf(u.item.widget)).join(', ')}',
      );
    }
    if (_name.text.trim().isEmpty) return;
    setState(() => _saving = true);
    final page = _draft();
    try {
      await _server.use(
        at: _address,
        (c) => c.savePage(
          ServerPage(
            id: widget.page.id,
            name: _name.text.trim(),
            layout: page.layout,
            html: page.html,
            items: page.asWritten ? null : page.items,
          ),
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      say(context, 'Not saved: ${reasonOf(e)}');
    }
  }

  Future<void> _leave() async {
    if (_picked != null) return setState(() => _picked = null);
    if (!_changed ||
        await confirm(
          context,
          title: 'Discard your changes?',
          text: 'The page stays as it was.',
          yes: 'Discard',
        )) {
      if (mounted) Navigator.pop(context);
    }
  }

  Widget _color(PageItem item, PageWidget widget) {
    final now = item.color.isNotEmpty
        ? item.color
        : widget.color.isEmpty
        ? 'white'
        : widget.color;
    final colors = Theme.of(context).colorScheme, mixed = isMixed(now);
    final own = !cardColors.containsKey(now);
    Widget swatch(
      String label,
      Color paint,
      bool on,
      VoidCallback onTap, [
      Widget? child,
    ]) => Semantics(
      button: true,
      selected: on,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: InkResponse(
          onTap: onTap,
          radius: 28,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: paint,
              border: Border.all(
                color: on ? colors.primary : colors.outline,
                width: on ? 4 : 1,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
    final paint = cardPaint(now);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          const Text('Card color'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(:key, :value) in cardColors.entries)
                swatch(
                  value.$1,
                  value.$2,
                  now == key,
                  () => _change(item.copyWith(color: key)),
                ),
              swatch(
                'Another color',
                own ? paint : colors.surface,
                own,
                () async {
                  final picked = await pickColor(context, paint);
                  if (picked != null && mounted) {
                    _change(item.copyWith(color: hexOf(picked)));
                  }
                },
                Icon(
                  Icons.colorize,
                  size: 18,
                  color: !own
                      ? colors.onSurface
                      : ThemeData.estimateBrightnessForColor(paint) ==
                            Brightness.dark
                      ? Colors.white
                      : Colors.black,
                ),
              ),
            ],
          ),
          Text(
            mixed
                ? 'The frame mixes this color from dots of its own. On a black '
                      'and white or gray frame the card is white or black.'
                : 'The frame’s own colors, which are the clearest.',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  List<Widget> _widgetOptions(_Placed one) {
    final theme = Theme.of(context), item = one.item;
    final widget = _kit.widget(item.widget);
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final zones = _kit.zonesFor(item, _layout);
    final inZone = [
      for (final i in _items)
        if (i.item.zone == item.zone) i,
    ];
    final ofFrame = [
      for (final s in widget?.settings ?? const <WidgetSetting>[])
        if (s.ofFrame) s.label.toLowerCase(),
    ];
    void move(int by) => _set(
      moveItem(_items, _items.indexOf(one), by, zoneOf: (i) => i.item.zone),
    );
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Text(
          widget?.description ?? 'This server no longer has this widget.',
          style: quiet,
        ),
      ),
      if (widget != null)
        SettingsGroup(
          children: [
            if (zones.length > 1)
              ListTile(
                title: const Text('Place'),
                subtitle: Text(zoneTitle(_layout, item.zone)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final zone = await pickOne(context, 'Place', {
                    for (final z in zones) z: zoneTitle(_layout, z),
                  }, item.zone);
                  if (zone == null || !mounted) return;
                  _change(
                    zone == 'cards'
                        ? item.copyWith(zone: zone)
                        : item.copyWith(zone: zone, size: '', color: ''),
                  );
                },
              ),
            if (item.zone == 'cards') ...[
              ListTile(
                title: const Text('Card size'),
                subtitle: Text(cardSizes[item.size] ?? item.size),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final size = await pickOne(
                    context,
                    'Card size',
                    cardSizes,
                    item.size,
                  );
                  if (size != null && mounted) {
                    _change(item.copyWith(size: size));
                  }
                },
              ),
              if (!widget.edge) _color(item, widget),
            ],
          ],
        ),
      if (widget != null && widget.look.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: WidgetSettingsFields(
            key: ValueKey(one.key),
            settings: widget.look,
            values: item.settings,
            missing: _tried ? _missing(item) : const {},
            onChanged: (settings) => _change(item.copyWith(settings: settings)),
          ),
        ),
      if (ofFrame.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Text(
            'Chosen on each frame that shows the page: ${ofFrame.join(', ')}.',
            style: quiet,
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            if (inZone.length > 1) ...[
              IconButton(
                onPressed: inZone.first == one ? null : () => move(-1),
                icon: const Icon(Icons.arrow_upward),
                tooltip: 'Move forward',
              ),
              IconButton(
                onPressed: inZone.last == one ? null : () => move(1),
                icon: const Icon(Icons.arrow_downward),
                tooltip: 'Move back',
              ),
            ],
            const Spacer(),
            if (item.zone != 'photo')
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                onPressed: () {
                  _set([
                    for (final i in _items)
                      if (i.key != one.key) i,
                  ]);
                  setState(() => _picked = null);
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove'),
              ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _pageOptions() {
    final theme = Theme.of(context);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: TextField(
          controller: _name,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: 'Name',
            counterText: '',
            border: const OutlineInputBorder(),
            errorText: _tried && _name.text.trim().isEmpty
                ? 'Give the page a name'
                : null,
          ),
          onChanged: (_) => setState(() => _changed = true),
        ),
      ),
      if (widget.page.frames.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Changes show on every frame with this page: '
            '${widget.page.frames.map((f) => f.name).join(', ')}.',
            style: theme.textTheme.bodySmall,
          ),
        ),
      SettingsGroup(
        children: [
          if (_inHtml && _asLayout != null)
            ListTile(
              leading: const Icon(Icons.undo),
              title: const Text('Back to the widgets'),
              subtitle: const Text('Without the changes made to the HTML'),
              onTap: _backToLayout,
            ),
          if (!_inHtml)
            ListTile(
              title: const Text('Layout'),
              subtitle: Text(pageLayouts[_layout] ?? _layout),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final choices = layoutChoices([
                  for (final l in _kit.layouts) l.id,
                ], _edited.$1);
                final layout = await pickOne(
                  context,
                  'Layout',
                  {for (final l in choices) l: pageLayouts[l] ?? l},
                  choices.contains(_layout)
                      ? _layout
                      : choices.firstWhere(
                          (l) => pageLayouts[l] == pageLayouts[_layout],
                          orElse: () => _layout,
                        ),
                );
                if (layout != null && mounted) _setLayout(layout);
              },
            ),
          ListTile(
            title: const Text('Seen on'),
            subtitle: Text(_names[_panel]!),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final panel = await pickOne(context, 'Seen on', _names, _panel);
              if (panel != null && mounted) setState(() => _panel = panel);
            },
          ),
        ],
      ),
      if (_lost.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Text(
            'This layout has no place for '
            '${_lost.map((i) => _kit.nameOf(i.widget)).join(', ')}.',
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
      if (_inHtml) ..._htmlOptions() else ..._widgetList(),
    ];
  }

  List<Widget> _htmlOptions() => [
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: TextField(
        controller: _html,
        focusNode: _htmlFocus,
        minLines: 8,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        // A phone would put “ for " and — for --
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        autocorrect: false,
        enableSuggestions: false,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
        decoration: const InputDecoration(
          labelText: 'HTML',
          alignLabelWithHint: true,
          border: OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() => _changed = true),
      ),
    ),
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          FilledButton.tonalIcon(
            onPressed: _insert,
            icon: const Icon(Icons.add),
            label: const Text('Insert'),
          ),
          TextButton(
            onPressed: () => openInBrowser(context, _guide),
            child: const Text('How to write a page'),
          ),
        ],
      ),
    ),
  ];

  List<Widget> _widgetList() {
    return [
      for (final zone in _kit.layout(_layout).zones)
        SettingsGroup(
          title: zoneTitle(_layout, zone),
          children: [
            for (final one in _items)
              if (one.item.zone == zone)
                _row(one, _tried && _missing(one.item).isNotEmpty),
          ],
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.tonalIcon(
          onPressed:
              _kit.addable(_layout, [for (final i in _items) i.item]).isEmpty
              ? null
              : _add,
          icon: const Icon(Icons.add),
          label: const Text('Add widget'),
        ),
      ),
      if (_kit.ownHtml)
        Center(
          child: TextButton.icon(
            onPressed: _turning ? null : _toHtml,
            icon: const Icon(Icons.code),
            label: const Text('Edit as HTML'),
          ),
        ),
    ];
  }

  Widget _row(_Placed one, bool bad) {
    final about = bad ? 'Not finished' : itemAbout(one.item);
    final error = Theme.of(context).colorScheme.error;
    return Arrangeable(
      id: '${one.key}',
      label: _kit.nameOf(one.item.widget),
      canMove: _canMove,
      onMove: _move,
      child: ListTile(
        leading: Icon(widgetIcon(one.item.widget)),
        title: Text(_kit.nameOf(one.item.widget)),
        subtitle: about.isEmpty
            ? null
            : Text(about, maxLines: 1, overflow: TextOverflow.ellipsis),
        textColor: bad ? error : null,
        iconColor: bad ? error : null,
        trailing: const Icon(Icons.chevron_right),
        onTap: () => setState(() => _picked = one.key),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final theme = Theme.of(context);
    return PopScope(
      canPop: _picked == null && !_changed && !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_saving) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: Text(
            current != null
                ? _kit.nameOf(current.item.widget)
                : widget.page.id == 0
                ? 'New page'
                : 'Edit page',
          ),
          actions: [
            if (_saving)
              const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              TextButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
        body: PageStage(
          preview: PagePreview(
            panel: _panels[_panel]!,
            page: _draft(keyed: true),
            picked: '$_picked',
            onDrawn: (items, unseen, cut) => setState(() {
              _inPage = items;
              _unseen = unseen;
              _cut = cut;
            }),
            canMove: _canMove,
            onMove: _inHtml ? null : _move,
            onPick: (id) {
              if (_inHtml) return _find(id);
              final key = int.tryParse(id);
              if (_items.any((i) => i.key == key)) {
                setState(() => _picked = key);
              }
            },
            nameOf: _nameOf,
            onProblem: (problem) => setState(() => _problem = problem),
          ),
          note: Text(
            _problem ??
                (_inHtml && _unseen.isNotEmpty
                    ? 'Takes no space here: ${_unseen.map(_nameOf).join(', ')}. '
                          'To be seen it needs a size.'
                    : _cut.isNotEmpty
                    ? '${_cut.map(_nameOf).join(', ')} '
                          '${_cut.length > 1 ? "don't" : "doesn't"} fit here. '
                          'Give ${_cut.length > 1 ? 'them' : 'it'} more space, '
                          'or the page fewer widgets.'
                    : _inHtml
                    ? 'Tap a widget to find it in the HTML'
                    : _known.map((i) => i.item.zone).toSet().length <
                          _known.length
                    ? 'Tap a widget to change it, or hold and drag it to '
                          'another place'
                    : 'Tap a widget to change it'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: _problem == null && _cut.isEmpty
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.error,
            ),
          ),
          options: ListView(
            key: ValueKey(_picked),
            padding: const EdgeInsets.only(bottom: 32),
            children: current == null
                ? _pageOptions()
                : _widgetOptions(current),
          ),
        ),
      ),
    );
  }
}
