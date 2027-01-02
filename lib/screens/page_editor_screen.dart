import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../providers/server_provider.dart';
import '../services/page_markup.dart';
import '../services/pages.dart';
import '../widgets/arrangeable.dart';
import '../widgets/color_pick.dart';
import '../widgets/connect_home.dart';
import '../widgets/dialogs.dart';
import '../widgets/html_field.dart';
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

/// A page, edited on a preview of it: a tap on a widget opens its settings. One
/// of HTML has the same, which changes only the tags in it, and its text.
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

  late WidgetSettings _settings = widget.page.settings;
  late final _html = TextEditingController(text: widget.page.html);
  final _htmlFocus = FocusNode();

  /// Whether the text of a page of HTML is shown, in place of its widgets. A
  /// new one is to be written first.
  late bool _writing = widget.page.id == 0;
  bool get _inCode => _inHtml && _writing;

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

  /// The widgets on the page. Those in HTML are known by where they come in it.
  List<_Placed> get _all => _inHtml
      ? [
          for (final (n, item) in placesIn(_html.text, _kit).indexed)
            _Placed(n + 1, item),
        ]
      : _items;

  _Placed? get _current => _all.where((i) => i.key == _picked).firstOrNull;

  /// The one in the HTML that the preview has as [id], null if it is gone: the
  /// preview can still be of what was there before. One without an ID has the
  /// one the server gave it.
  int? _keyOf(String id) {
    final all = _all;
    for (final one in all) {
      if (id.isNotEmpty && one.item.id == id) return one.key;
    }
    final n = _inPage.indexWhere((i) => i.id == id);
    final there = n < 0 ? null : all.elementAtOrNull(n);
    return there != null && there.item.id.isEmpty ? there.key : null;
  }

  /// What the preview has as the one picked
  String? get _pickedId => _picked == null
      ? null
      : _inPage.where((i) => _keyOf(i.id) == _picked).firstOrNull?.id;

  /// A placeholder is called what the page calls it, whatever is there
  String _titleOf(PageItem item) => !item.open
      ? _kit.nameOf(item.widget)
      : item.label.isEmpty
      ? 'Any widget'
      : item.label;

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
          settings: _settings,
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

  /// Back to the widgets: those in the HTML, or as they were if nothing was
  /// written.
  void _toWidgets() => setState(() {
    _writing = false;
    if (_asLayout == null || _html.text != _turnedInto) return;
    _layout = _asLayout!;
    _asLayout = null;
  });

  /// Shows the HTML, with the one at [n] selected.
  void _write([int n = -1]) {
    setState(() {
      _picked = null;
      _writing = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _find(n);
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
        _writing = true;
        _picked = null;
        _html.text = _turnedInto = html;
        _changed = true;
      });
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
    } finally {
      if (mounted) setState(() => _turning = false);
    }
  }

  /// Selects in the HTML what was tapped in the preview.
  void _find(int n) {
    final at = tagAt(_html.text, n);
    if (at != null) _select(at.$1, at.$2);
  }

  void _select(int from, int to) {
    _htmlFocus.requestFocus();
    _html.selection = TextSelection(baseOffset: from, extentOffset: to);
    // A field that has the focus already doesn't scroll to it
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _htmlFocus.context
          ?.findAncestorStateOfType<EditableTextState>()
          ?.bringIntoView(TextPosition(offset: from));
    });
  }

  /// Selects the line that is wrong.
  void _toProblem() {
    final line = lineIn(_problem ?? ''), lines = _html.text.split('\n');
    if (line < 1 || line > lines.length) return;
    final from = lines.take(line - 1).fold(0, (sum, l) => sum + l.length + 1);
    _select(from, from + lines[line - 1].length);
  }

  Future<void> _insert() async {
    final at = _html.selection, text = _html.text;
    final id = await pickWidget(
      context,
      widget.data,
      'Insert',
      _kit.widgets,
      now: noWidget,
      first: {'': 'Placeholder', settingTag: 'Setting'},
      firstAbout: {
        '': 'Each frame with the page chooses what is there',
        settingTag: 'Each frame chooses it, and your CSS goes by it',
      },
      firstIcons: {'': Icons.add_box_outlined, settingTag: Icons.tune_outlined},
    );
    if (id == null || !mounted) return;
    final tag = id == settingTag ? id : tagFor(_kit.widget(id));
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
    for (final s in missingOf(_kit.lookOf(item, _layout), item.settings)) s.key,
  };

  void _set(List<_Placed> items) => setState(() {
    _items = items;
    _changed = true;
  });

  void _change(PageItem item) {
    if (_inHtml) {
      return _rewrite(withPlace(_html.text, _picked! - 1, item, _kit));
    }
    _set([
      for (final one in _items)
        one.key == _picked ? _Placed(one.key, item) : one,
    ]);
  }

  void _rewrite(String html) => setState(() {
    _html.text = html;
    _changed = true;
  });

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
            settings: page.settings,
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

  List<Widget> _colors(PageItem item, PageWidget widget) {
    // A card in HTML has none of its own
    final card = _inHtml
        ? item.color
        : [item.color, widget.color, 'white'].firstWhere((c) => c != '');
    final text = item.textColor, type = _panels[_panel]!.displayType;
    return [
      ColorPick(
        label: 'Card color',
        value: card,
        none: _inHtml,
        displayType: type,
        onChanged: (color) => _change(item.copyWith(color: color)),
        note: switch ((colorsFor(type) != cardColors, isMixed(card, type))) {
          _ when card.isEmpty => 'What is behind it on the page shows through.',
          (true, true) =>
            'This frame mixes it from dots of its own. All frames that show '
                'the page get what you choose.',
          (true, false) =>
            'One of the clearest on this frame. All frames that show the page '
                'get what you choose.',
          (false, true) => 'A frame mixes this color from dots of its own.',
          (false, false) =>
            'One of the colors of most color frames, which are the clearest.',
        },
      ),
      ColorPick(
        label: 'Text color',
        value: text,
        automatic: true,
        displayType: type,
        onChanged: (color) => _change(item.copyWith(textColor: color)),
        note: text.isEmpty
            ? null
            : card.isNotEmpty && isFaint(cardPaint(text), cardPaint(card))
            ? 'Hard to read on this card.'
            : isMixed(text, type)
            ? 'The frame mixes this color from dots of its own, which can '
                  'make small text hard to read.'
            : null,
      ),
      if (widget.accent.isNotEmpty)
        ColorPick(
          label: '${widget.accent} color',
          value: item.accentColor,
          automatic: true,
          displayType: type,
          onChanged: (color) => _change(item.copyWith(accentColor: color)),
        ),
    ];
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
          item.open
              ? 'A place that each frame with the page fills, with any widget '
                    'or none'
              : widget?.description ?? 'This server no longer has this widget.',
          style: quiet,
        ),
      ),
      if (item.open) ..._placeholder(one),
      if (widget != null)
        SettingsGroup(
          children: [
            if (zones.length > 1 && !_inHtml)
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
                        : item.offCard.copyWith(zone: zone),
                  );
                },
              ),
            if (item.zone == 'cards') ...[
              if (!_inHtml)
                ListTile(
                  title: const Text('Card size'),
                  subtitle: Text(
                    item.size == 'short'
                        ? 'Short: two have the space of a small one, and one '
                              'alone fills it'
                        : cardSizes[item.size] ?? item.size,
                  ),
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
              if (!widget.edge) ..._colors(item, widget),
            ],
            if (_inHtml && !widget.edge)
              ListTile(
                title: const Text('Text size'),
                subtitle: Text(_percent(item.scale)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final scale = await pickOne(context, 'Text size', {
                    for (final s in {...textSizes, item.scale}.toList()..sort())
                      s: _percent(s),
                  }, item.scale);
                  if (scale != null && mounted) {
                    _change(item.copyWith(scale: scale));
                  }
                },
              ),
          ],
        ),
      if (_kit.lookOf(item, _layout) case final look when look.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: WidgetSettingsFields(
            key: ValueKey((one.key, item.widget)),
            settings: look,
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
      if (_inHtml)
        SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.code),
              title: const Text('Show in the HTML'),
              subtitle: const Text(
                'Where it is, and how large, is up to the HTML',
              ),
              onTap: () => _write(one.key - 1),
            ),
          ],
        )
      else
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

  static String _percent(num scale) => '${(scale * 100).round()}%';

  /// What only a placeholder has.
  List<Widget> _placeholder(_Placed one) {
    final item = one.item;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: TextFormField(
          key: ValueKey('name ${one.key}'),
          initialValue: item.label,
          maxLength: 60,
          decoration: const InputDecoration(
            labelText: 'Name',
            counterText: '',
            border: OutlineInputBorder(),
          ),
          onChanged: (label) => _change(_current!.item.copyWith(label: label)),
        ),
      ),
      SettingsGroup(
        children: [
          ListTile(
            title: const Text('Starts with'),
            subtitle: Text(
              item.widget.isEmpty ? 'Nothing' : _kit.nameOf(item.widget),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final now = item.widget.isEmpty ? noWidget : item.widget;
              final id = await pickWidget(
                context,
                widget.data,
                'Starts with',
                _kit.choicesFor(_draft(), item, const []),
                now: now,
                first: {noWidget: 'Nothing'},
                firstIcons: {noWidget: Icons.block},
              );
              if (id == null || id == now || !mounted) return;
              _change(
                item.copyWith(
                  widget: id == noWidget ? '' : id,
                  settings: const {},
                  accentColor: '',
                ),
              );
            },
          ),
        ],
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
          if (_inCode)
            ListTile(
              leading: const Icon(Icons.widgets_outlined),
              title: const Text('Back to the widgets'),
              onTap: _toWidgets,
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
      if (_inHtml && !_inCode) ..._startsWith(settingsIn(_html.text)),
      if (_kit.formOf(_draft()) case final form when form.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: WidgetSettingsFields(
            settings: form,
            values: _kit.pageSettings(_draft()),
            onChanged: (settings) => setState(() {
              _settings = settings;
              _changed = true;
            }),
          ),
        ),
      if (_inCode)
        ..._htmlOptions()
      else if (_inHtml)
        ..._listInHtml()
      else
        ..._widgetList(),
    ];
  }

  /// What frames start with for the settings in the HTML.
  List<Widget> _startsWith(List<WidgetSetting> form) => [
    if (form.isNotEmpty) ...[
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: WidgetSettingsFields(
          settings: form,
          values: {for (final s in form) s.key: s.initial},
          onChanged: (values) => _rewrite(withDefaults(_html.text, values)),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Text(
          'What frames start with. Each can choose its own.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ],
  ];

  List<Widget> _listInHtml() {
    final all = _all;
    String aboutOf(PageItem item) {
      if (item.open) {
        return item.widget.isEmpty
            ? ''
            : 'Starts with ${_kit.nameOf(item.widget)}';
      }
      // Two of the same are told apart by their ids
      final twins = all.where((one) => one.item.widget == item.widget);
      final about = itemAbout(item);
      return about.isEmpty && twins.length > 1 ? item.id : about;
    }

    return [
      SettingsGroup(
        title: 'Widgets',
        children: [
          for (final one in all)
            ListTile(
              leading: Icon(
                one.item.open
                    ? Icons.add_box_outlined
                    : widgetIcon(_kit.widget(one.item.widget)),
              ),
              title: Text(_titleOf(one.item)),
              subtitle: switch (aboutOf(one.item)) {
                '' => null,
                final about => Text(
                  about,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              },
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _picked = one.key),
            ),
          ListTile(
            leading: const Icon(Icons.code),
            title: const Text('Edit as HTML'),
            subtitle: const Text(
              'To add and move widgets, and change all else',
            ),
            onTap: _write,
          ),
        ],
      ),
    ];
  }

  List<Widget> _htmlOptions() => [
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: HtmlField(
        controller: _html,
        focusNode: _htmlFocus,
        wrong: lineIn(_problem ?? ''),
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
        leading: Icon(widgetIcon(_kit.widget(one.item.widget))),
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
                ? _titleOf(current.item)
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
        body: PageStage.above(
          preview: PagePreview(
            panel: _panels[_panel]!,
            page: _draft(keyed: true),
            typing: _inCode,
            picked: _inHtml ? _pickedId : '$_picked',
            onDrawn: (items, unseen, cut) => setState(() {
              _inPage = items;
              _unseen = unseen;
              _cut = cut;
            }),
            canMove: _canMove,
            onMove: _inHtml ? null : _move,
            onPick: (id) {
              final key = _inHtml ? _keyOf(id) : int.tryParse(id);
              if (_inCode) return _find((key ?? 0) - 1);
              if (_all.any((i) => i.key == key)) {
                setState(() => _picked = key);
              }
            },
            nameOf: _inHtml ? _titleOf : _nameOf,
            onProblem: (problem) => setState(() => _problem = problem),
          ),
          note: switch (Text(
            _problem ??
                (_inHtml && _unseen.isNotEmpty
                    ? 'Takes no space here: ${_unseen.map(_nameOf).join(', ')}. '
                          'To be seen it needs a size.'
                    : _cut.isNotEmpty
                    ? '${_cut.map(_nameOf).join(', ')} '
                          '${_cut.length > 1 ? "don't" : "doesn't"} fit here. '
                          'Give ${_cut.length > 1 ? 'them' : 'it'} more space, '
                          'or the page fewer widgets.'
                    : _inCode
                    ? 'Tap a widget to find it in the HTML'
                    : !_inHtml &&
                          _known.map((i) => i.item.zone).toSet().length <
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
          )) {
            final text when _inCode && lineIn(_problem ?? '') > 0 => Semantics(
              button: true,
              hint: 'Go to the line',
              child: InkWell(
                onTap: _toProblem,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: text,
                ),
              ),
            ),
            final text => text,
          },
          options: ListView(
            key: ValueKey((_picked, _inCode)),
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
