import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/cron.dart';
import '../services/pages.dart';
import '../services/server_schedules.dart';
import '../services/server_sources.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/server_source_fields.dart';
import 'page_setup_screen.dart';

/// Full-screen editor for the rotation schedule. Pops with the compiled
/// `List<String>` of cron expressions, or with [schedules] given, the frame's
/// `rotate_schedules` (null if cancelled), or a [ServerScheduleEdit] when some
/// show the PhotoFrame server's photos.
class RotationScheduleScreen extends StatefulWidget {
  final List<String> initial;
  // The frame's schedules, each with its own image source (#180); null on
  // firmware before them, whose source is device-wide
  final List<Map<String, dynamic>>? schedules;
  final QuietHours? sleep;
  // False when the device runs pre-cron firmware, which only understands a
  // single every-day interval. Drives an advisory banner.
  final bool supportsCron;

  /// Reads what the PhotoFrame server offers the frame's [schedules]; null
  /// when it doesn't have the frame. Not given without a server.
  final Future<ServerSchedules?> Function()? loadServer;

  /// The ID of the schedule to turn to the server's photos, still to be saved
  final String? toServer;

  /// Whether the frame can rotate pictures of its own
  final bool hasStorage;
  const RotationScheduleScreen({
    super.key,
    this.hasStorage = true,
    this.loadServer,
    this.toServer,
    this.initial = const [],
    this.schedules,
    this.sleep,
    this.supportsCron = true,
  });

  @override
  State<RotationScheduleScreen> createState() => _RotationScheduleScreenState();
}

class _RotationScheduleScreenState extends State<RotationScheduleScreen> {
  late List<ScheduleCard> _cards;
  // The schedules shown open; the rest show a one-line summary
  final Set<ScheduleCard> _open = Set.identity();
  ServerSchedules? _server;
  bool _loadingServer = false;

  /// The schedules as they were opened, to save only a change. Empty when the
  /// frame has none, and the one shown is new.
  List<(ScheduleCard, String, ServerPick?)> _saved = const [];

  /// Why the server's photos can't be chosen
  String? _noServer;

  @override
  void initState() {
    super.initState();
    var known = (widget.schedules ?? widget.initial).isNotEmpty;
    if (widget.schedules != null) {
      _cards = cardsFromSchedules(widget.schedules!);
    } else if (widget.supportsCron) {
      _cards = cardsFromCron(widget.initial);
    } else {
      // Pre-cron firmware only understands a single every-day interval. Derive
      // it from the current schedule and edit it with the simplified form, so
      // the user never builds something the device can't run.
      final seconds = cronToInterval(widget.initial);
      known = known && seconds != null;
      _cards = [_intervalCard(seconds ?? 3600)];
      _open.add(_cards.single);
    }
    if (known) _saved = [for (final c in _cards) (c, _textOf(c), null)];
    if (_withSettings && widget.loadServer != null) _loadServer();
  }

  String _textOf(ScheduleCard card) => jsonEncode(
    _withSettings ? schedulesFromCards([card]) : compileCard(card),
  );

  bool get _changed {
    if (_cards.length != _saved.length) return true;
    for (final (i, (card, text, pick)) in _saved.indexed) {
      final now = _cards[i].pick;
      if (!identical(card, _cards[i]) || text != _textOf(card)) return true;
      if (now == null ? pick != null : !now.sameAs(pick)) return true;
    }
    return false;
  }

  Future<void> _loadServer() async {
    _loadingServer = true;
    try {
      _server = await widget.loadServer!().timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw 'it did not answer.',
      );
      _noServer = _server == null
          ? 'To use photos from your PhotoFrame server here, add this frame '
                'to it first, under Settings.'
          : null;
      _server?.adopt(_cards);
      // The times may have been changed meanwhile
      _saved = [
        for (final (card, text, _) in _saved) (card, text, card.pick?.copy()),
      ];
      if (_cards.where((c) => c.id == widget.toServer).firstOrNull
          case final card? when _server != null) {
        if (card.pick == null) _server!.use(card, _cards);
        _open.add(card);
      }
    } catch (e) {
      _noServer = "Your PhotoFrame server's photos can't be chosen now: $e";
    }
    if (!mounted) return;
    setState(() => _loadingServer = false);
    if (_cards.any((c) => c.pick?.page != null)) await _namePages();
  }

  Object get _result {
    final server = _server;
    if (!_withSettings) return _compiled;
    if (server != null && _cards.any((c) => c.pick != null)) {
      return ServerScheduleEdit(server, _cards);
    }
    return schedulesFromCards(_cards);
  }

  String _describe(ScheduleCard card) => switch (card.pick) {
    _ when !_withSettings => describeCard(card),
    final pick? => '${describeCard(card)} \u2022 ${_server!.labelOf(pick)}',
    null => describeSchedule(card),
  };

  ScheduleCard _intervalCard(int seconds) {
    final card = ScheduleCard();
    card.mode = 'interval';
    card.daysMode = 'everyday';
    card.fromHour = 0;
    card.toHour = 23;
    if (seconds >= 3600 && seconds % 3600 == 0) {
      card.unit = 'hours';
      card.every = seconds ~/ 3600;
    } else {
      card.unit = 'minutes';
      card.every = seconds < 60 ? 1 : seconds ~/ 60;
    }
    return card;
  }

  bool get _withSettings => widget.schedules != null;
  List<String> get _compiled => compileCards(_cards);
  int get _totalRules => _compiled.length;

  static const _dayOrder = [1, 2, 3, 4, 5, 6, 0]; // Mon..Sun (cron dow)

  List<int> _everyItems(String unit) => unit == 'hours'
      ? const [1, 2, 3, 4, 6, 8, 12]
      : const [5, 10, 15, 20, 30];

  // Preset steps for the given unit, guaranteeing the current value is present
  // (a device-derived interval may not be one of the presets).
  List<int> _everyItemsFor(String unit, int current) {
    final base = List<int>.from(_everyItems(unit));
    if (!base.contains(current)) {
      base
        ..add(current)
        ..sort();
    }
    return base;
  }

  Future<void> _editTime(ScheduleCard card, int idx) async {
    final parts = card.times[idx].split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(parts[0]) ?? 0,
        minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        card.times[idx] =
            '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
        card.times.sort();
      });
    }
  }

  String _formatRun(DateTime d) {
    final dow = dayLabels[d.weekday % 7];
    return '$dow ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  // The device rejects the whole config on any invalid rule or a rule set
  // over the 7-rule budget, so only allow saving a schedule it will accept.
  bool get _canSave =>
      !_loadingServer &&
      _changed &&
      _compiled.isNotEmpty &&
      _totalRules <= 7 &&
      _compiled.every(isValidCron) &&
      (!_withSettings || _cards.every((c) => _problem(c) == null));

  /// The card of each rule, by the rule's index
  List<ScheduleCard> get _cardOfRule => [
    for (final card in _cards)
      for (final _ in compileCard(card)) card,
  ];

  /// What [card] shows, as told apart from another's
  String _sourceKey(ScheduleCard card) => switch (card.pick) {
    // They share a URL: the server knows them by their schedules
    final pick? => [
      'server',
      pick.source,
      ..._server!.chosen(pick).toList()..sort(),
      if (pick.source == ServerSources.page) '${pick.page}',
      if (ServerSources.usesAi(pick)) pick.prompt.text.trim(),
      if (ServerSources.usesWeb(pick)) ...addressesIn(pick.addresses ?? ''),
    ].join('\n'),
    null => card.source == 'url' ? 'url ${card.url.trim()}' : 'storage',
  };

  /// Says which schedule wins a minute that two of different sources have
  String? get _conflict {
    if (!_withSettings) return null;
    final cards = _cardOfRule;
    final conflict = sourceConflict(_compiled, [
      for (final card in cards) _sourceKey(card),
    ]);
    if (conflict == null) return null;
    int number(int rule) => _cards.indexOf(cards[rule]) + 1;
    final first = number(conflict.first), second = number(conflict.second);
    return 'Schedules $first and $second both change the picture on '
        '${dayLabels[conflict.day]} at '
        '${_clock(conflict.hour, conflict.minute)}. Schedule $first wins.';
  }

  static String _clock(int hour, int minute) =>
      '${'$hour'.padLeft(2, '0')}:${'$minute'.padLeft(2, '0')}';

  // A new schedule starts from the last one's settings, so a token isn't
  // retyped
  ScheduleCard _newCard() {
    final card = ScheduleCard(id: newScheduleId());
    if (_withSettings && _cards.isNotEmpty) card.copySettingsFrom(_cards.last);
    return card;
  }

  @override
  Widget build(BuildContext context) {
    // Named only if they differ
    final named = _withSettings && _cards.map(_sourceKey).toSet().length > 1;
    final cards = _cardOfRule;
    final upcoming = [
      for (final run in nextRunsByRule(
        _compiled,
        sleep: widget.sleep,
        count: 4,
      ))
        [
          _formatRun(run.at),
          if (named)
            switch (cards[run.rule]) {
              ScheduleCard(:final pick?) => _server!.nameOf(pick.source),
              final card => sourceName(card),
            },
        ].join(' \u2022 '),
    ];

    return PageScaffold(
      appBar: AppBar(
        title: const Text('Rotation schedule'),
        actions: [
          TextButton(
            onPressed: _canSave
                ? () => Navigator.pop<Object>(context, _result)
                : null,
            child: const Text('Save'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (_loadingServer) const LinearProgressIndicator(),
          if (_noServer case final reason?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(reason, style: Theme.of(context).textTheme.bodySmall),
            ),
          if (!widget.supportsCron)
            Card(
              color: Theme.of(context).colorScheme.secondaryContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  "This frame's firmware only supports a simple repeating "
                  'interval. Update the firmware for day-of-week and '
                  'specific-time schedules.',
                ),
              ),
            ),
          for (var i = 0; i < _cards.length; i++) _buildCard(i, _cards[i]),
          if (widget.supportsCron) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _totalRules >= 7
                  ? null
                  : () => setState(() {
                      final card = _newCard();
                      _cards.add(card);
                      _open.add(card);
                    }),
              icon: const Icon(Icons.add),
              label: const Text('Add another schedule'),
            ),
            if (_totalRules > 7)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  'This uses $_totalRules rules, but the frame takes at most 7. '
                  'Remove a schedule or simplify the specific times.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
          if (_conflict case final conflict?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(conflict),
            ),
          const Divider(height: 32),
          Text(
            'Upcoming rotations',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 8),
          if (upcoming.isEmpty)
            const Text(
              'No upcoming rotations for this schedule.',
              style: TextStyle(color: Colors.grey),
            )
          else ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final r in upcoming) Chip(label: Text(r))],
            ),
            const SizedBox(height: 6),
            Text(
              "Times shown in this phone's time zone; the frame follows its own "
              'time zone setting.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }

  /// What keeps the server from making pictures for [card], if it should.
  String? _aiProblem(ScheduleCard card) {
    final pick = card.pick;
    if (pick == null || !ServerSources.usesAi(pick)) return null;
    if (pick.prompt.text.trim().isEmpty) {
      return 'Say what the pictures should show';
    }
    return pick.prompt.maker.isEmpty
        ? 'Your server needs an AI API key first'
        : null;
  }

  // What keeps a schedule from being saved, for its collapsed summary
  String? _problem(ScheduleCard card) {
    if (!compileCard(card).every(isValidCron)) return 'Invalid cron rule';
    if (!_withSettings) return null;
    if (card.source == 'url' && !scheduleUrlValid(card.url)) {
      return 'Needs an http:// or https:// image URL';
    }
    // The frame refuses these, and with them all the others
    if (card.source == 'storage' && !widget.hasStorage) {
      return 'This frame has no storage to rotate from';
    }
    if (card.pick case ServerPick(source: ServerSources.page, page: null)) {
      return 'Choose a page';
    }
    if (card.pick case ServerPick(:final addresses?) && final pick
        when ServerSources.usesWeb(pick)) {
      return addressProblem(addresses);
    }
    return _aiProblem(card);
  }

  Widget _buildCard(int idx, ScheduleCard card) {
    final remove = _cards.length > 1
        ? IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Remove schedule ${idx + 1}',
            onPressed: () => setState(() {
              _open.remove(card);
              _cards.removeAt(idx);
            }),
          )
        : null;
    final problem = _problem(card);
    final theme = Theme.of(context);
    final open = _open.contains(card);
    return Card(
      key: ObjectKey(card),
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: Text(
              'Schedule ${idx + 1}',
              style: theme.textTheme.titleSmall,
            ),
            subtitle: Text(
              problem == null
                  ? _describe(card)
                  : '${_describe(card)} \u2022 $problem',
              style: problem == null
                  ? null
                  : TextStyle(color: theme.colorScheme.error),
            ),
            onTap: () =>
                setState(() => open ? _open.remove(card) : _open.add(card)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?remove,
                Icon(open ? Icons.expand_less : Icons.expand_more),
              ],
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _cardBody(idx, card),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _cardBody(int idx, ScheduleCard card) {
    return [
      if (card.raw != null) _buildRaw(card) else _buildBuilder(card),
      // Raw cron editing is meaningless on pre-cron firmware.
      if (widget.supportsCron)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(() {
              if (_withSettings) {
                // A schedule keeps all its rules, and its settings
                if (card.raw == null) {
                  card.raw = compileCard(card).join('\n');
                } else {
                  final next = cardFromRules(compileCard(card))
                    ..id = card.id
                    ..extra = card.extra
                    ..copySettingsFrom(card);
                  _cards[idx] = next;
                  if (_open.remove(card)) _open.add(next);
                }
              } else if (card.raw == null) {
                final rules = compileCard(card);
                card.raw = rules.isNotEmpty ? rules.first : '0 */12 *';
                // A times card with several distinct minutes compiles to
                // several rules; split the extras into their own advanced
                // cards so none are lost.
                if (rules.length > 1) {
                  final more = [
                    for (final r in rules.skip(1)) ScheduleCard(raw: r),
                  ];
                  _cards.insertAll(idx + 1, more);
                  _open.addAll(more);
                }
              } else {
                // Re-derive the builder state from the edited expression
                // when possible; unmappable ones stay in advanced mode.
                final next = cardFromCron(card.raw!);
                _cards[idx] = next;
                if (_open.remove(card)) _open.add(next);
              }
            }),
            child: Text(card.raw != null ? 'Use builder' : 'Advanced (cron)'),
          ),
        ),
      if (_withSettings) ..._buildSource(card),
    ];
  }

  Widget _buildRaw(ScheduleCard card) {
    final valid = compileCard(card).every(isValidCron);
    return TextFormField(
      initialValue: card.raw,
      minLines: 1,
      maxLines: _withSettings ? 7 : 1,
      decoration: InputDecoration(
        labelText: 'Cron expression',
        helperText: _withSettings
            ? 'minute hour day-of-week, a rule per line'
            : 'minute hour day-of-week',
        border: const OutlineInputBorder(),
        errorText: valid ? null : 'Invalid cron expression',
      ),
      onChanged: (v) => setState(() => card.raw = v),
    );
  }

  // Where the schedule's pictures come from
  List<Widget> _buildSource(ScheduleCard card) {
    // Until then a URL may be the server's, whose token must stay with it
    if (_loadingServer) {
      return const [
        Divider(height: 24),
        Text("Reading your PhotoFrame server's photos…"),
      ];
    }
    final server = serverOf(card.url);
    final shared =
        server.isNotEmpty &&
        _cards.any((c) => !identical(c, card) && serverOf(c.url) == server);
    Widget field(
      String label,
      String value,
      ValueChanged<String> onChanged, {
      String? hint,
      String? error,
      bool obscure = false,
    }) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TextFormField(
        initialValue: value,
        obscureText: obscure,
        decoration: InputDecoration(
          labelText: label,
          helperText: hint,
          errorText: error,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (v) => setState(() => onChanged(v)),
      ),
    );
    return [
      const Divider(height: 24),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          _dropdown<String>(
            label: 'Source',
            value: card.pick != null ? 'server' : card.source,
            items: {
              // One set before its card was taken out still shows
              if (widget.hasStorage || card.source == 'storage')
                'storage': 'Frame storage',
              'url': 'URL',
              if (_server != null) 'server': 'Server',
            },
            width: 180,
            onChanged: (v) => setState(() {
              if (v == 'server') {
                if (card.pick == null) _server!.use(card, _cards);
                return;
              }
              // A storage schedule may still hold the server's from before
              if (card.pick != null ||
                  (v == 'url' && (_server?.isServerUrl(card.url) ?? false))) {
                ServerSchedules.leave(card);
              }
              card.source = v;
              adoptManageConfig(_cards, card);
            }),
          ),
          if (card.source == 'storage')
            _dropdown<String>(
              label: 'Order',
              value: card.order,
              items: const {'random': 'Random', 'sequential': 'In order'},
              onChanged: (v) => setState(() => card.order = v),
            ),
        ],
      ),
      if (card.pick case final pick?) ..._buildPick(pick),
      if (card.source == 'url' && card.pick == null) ...[
        field(
          'Image URL',
          card.url,
          (v) {
            card.url = v;
            adoptManageConfig(_cards, card);
          },
          error: scheduleUrlValid(card.url)
              ? null
              : 'Enter an http:// or https:// URL',
        ),
        field(
          'Access token (optional)',
          card.accessToken,
          (v) => card.accessToken = v,
          hint: 'Sent as Authorization: Bearer, to this URL only',
          obscure: true,
        ),
        field(
          'Custom header name',
          card.headerKey,
          (v) => card.headerKey = v.trim(),
        ),
        field(
          'Custom header value',
          card.headerValue,
          (v) => card.headerValue = v,
          obscure: true,
        ),
        if (widget.hasStorage)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Save downloaded images to Downloads album'),
            value: card.saveDownloaded,
            onChanged: (v) => setState(() => card.saveDownloaded = v),
          ),
      ],
      if (card.source == 'url')
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text("Let this server manage the frame's settings"),
          subtitle: Text(
            'Its responses may change this frame\'s settings, as the '
            'PhotoFrame server does. Only for a server you trust.'
            '${shared ? ' Applies to every schedule using this server.' : ''}',
          ),
          value: card.manageConfig,
          onChanged: (v) => setState(() {
            card.manageConfig = v;
            shareManageConfig(_cards, card);
          }),
        ),
    ];
  }

  Map<int, String> _pageNames = const {};

  Future<void> _namePages() async {
    try {
      final pages = await context.read<ServerProvider>().use((c) => c.pages());
      if (!mounted || pages == null) return;
      setState(() => _pageNames = {for (final p in pages) p.id: p.name});
    } catch (e) {
      debugPrint('Pages: $e');
    }
  }

  /// Photos a page that is new to [pick] starts with
  Map<String, dynamic>? _photosOf(ServerPick pick) {
    final from = _shownBefore[pick];
    return from == null || from.source.isEmpty
        ? null
        : photosFrom(_server!, from);
  }

  /// What a schedule had before it was turned to a page
  final _shownBefore = Map<ServerPick, ServerPick>.identity();

  Future<void> _choosePage(ServerPick pick) async {
    final chosen = await Navigator.push<PageChoice>(
      context,
      MaterialPageRoute(
        builder: (_) => PageSetupScreen(
          frame: _server!.frame,
          page: pick.page,
          setups: pick.setups,
          photos: _photosOf(pick),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      pick.page = chosen.page;
      pick.setups[chosen.page] = chosen.spots;
    });
    await _namePages();
  }

  // Which of the PhotoFrame server's photos the schedule shows
  List<Widget> _buildPick(ServerPick pick) {
    final server = _server!;
    return [
      const SizedBox(height: 12),
      _dropdown<String>(
        label: 'Source on your server',
        value: pick.source,
        items: server.sources(pick.source),
        width: double.infinity,
        onChanged: (v) {
          if (v == ServerSources.page && pick.source != v) {
            _shownBefore[pick] = pick.copy();
          }
          setState(() => pick.source = v);
          if (v == ServerSources.page && pick.page == null) _choosePage(pick);
        },
      ),
      if (pick.source == ServerSources.page)
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: const Text('Page'),
          subtitle: Text(
            pick.page == null
                ? 'Not chosen'
                : _pageNames[pick.page] ?? 'Tap to see or change it',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _choosePage(pick),
        ),
      ServerSourceFields(
        key: ValueKey(pick.source),
        sources: server,
        makers: server.makers,
        pick: pick,
        onChanged: () => setState(() {}),
      ),
    ];
  }

  // Simplified editor for pre-cron firmware: a single every-day interval.
  Widget _buildIntervalSimple(ScheduleCard card) {
    final items = _everyItemsFor(card.unit, card.every);
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _dropdown<int>(
          label: 'Every',
          value: items.contains(card.every) ? card.every : items.first,
          items: {for (final v in items) v: '$v'},
          onChanged: (v) => setState(() => card.every = v),
        ),
        _dropdown<String>(
          label: 'Unit',
          value: card.unit,
          items: const {'minutes': 'minutes', 'hours': 'hours'},
          onChanged: (v) => setState(() => card.unit = v),
        ),
      ],
    );
  }

  Widget _buildBuilder(ScheduleCard card) {
    if (!widget.supportsCron) return _buildIntervalSimple(card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Days
        Wrap(
          spacing: 6,
          children: [
            for (final m in const [
              'everyday',
              'weekdays',
              'weekends',
              'custom',
            ])
              ChoiceChip(
                label: Text(_daysModeLabel(m)),
                selected: card.daysMode == m,
                onSelected: (_) => setState(() => card.daysMode = m),
              ),
          ],
        ),
        if (card.daysMode == 'custom')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 6,
              children: [
                for (final d in _dayOrder)
                  FilterChip(
                    label: Text(dayLabels[d]),
                    selected: card.customDays.contains(d),
                    onSelected: (sel) => setState(() {
                      if (sel) {
                        card.customDays.add(d);
                      } else if (card.customDays.length > 1) {
                        // Keep at least one day — an empty set compiles to
                        // "every day", the opposite of the apparent intent.
                        card.customDays.remove(d);
                      }
                    }),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        // Mode
        Wrap(
          spacing: 6,
          children: [
            ChoiceChip(
              label: const Text('Throughout the day'),
              selected: card.mode == 'interval',
              onSelected: (_) => setState(() => card.mode = 'interval'),
            ),
            ChoiceChip(
              label: const Text('At specific times'),
              selected: card.mode == 'times',
              onSelected: (_) => setState(() => card.mode = 'times'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (card.mode == 'interval')
          _buildInterval(card)
        else
          _buildTimes(card),
      ],
    );
  }

  Widget _buildInterval(ScheduleCard card) {
    final everyItems = _everyItemsFor(card.unit, card.every);
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _dropdown<int>(
          label: 'Every',
          value: everyItems.contains(card.every)
              ? card.every
              : everyItems.first,
          items: {for (final v in everyItems) v: '$v'},
          onChanged: (v) => setState(() => card.every = v),
        ),
        _dropdown<String>(
          label: 'Unit',
          value: card.unit,
          items: const {'minutes': 'minutes', 'hours': 'hours'},
          onChanged: (v) => setState(() => card.unit = v),
        ),
        _dropdown<int>(
          label: 'From',
          value: card.fromHour,
          items: {
            for (var h = 0; h < 24; h++)
              h: '${h.toString().padLeft(2, '0')}:00',
          },
          onChanged: (v) => setState(() {
            // The device can't express a window that wraps past midnight.
            card.fromHour = v;
            if (card.toHour < v) card.toHour = v;
          }),
        ),
        _dropdown<int>(
          label: 'To',
          value: card.toHour,
          items: {
            for (var h = card.fromHour; h < 24; h++)
              h: '${h.toString().padLeft(2, '0')}:00',
          },
          onChanged: (v) => setState(() => card.toHour = v),
        ),
      ],
    );
  }

  Widget _buildTimes(ScheduleCard card) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < card.times.length; i++)
          InputChip(
            label: Text(card.times[i]),
            onPressed: () => _editTime(card, i),
            onDeleted: () => setState(() {
              card.times.removeAt(i);
              if (card.times.isEmpty) card.times.add('12:00');
            }),
          ),
        TextButton.icon(
          onPressed: () => setState(() {
            card.times.add('12:00');
            card.times.sort();
          }),
          icon: const Icon(Icons.add),
          label: const Text('Add time'),
        ),
      ],
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required Map<T, String> items,
    required ValueChanged<T> onChanged,
    double width = 140,
  }) {
    return SizedBox(
      width: width,
      child: DropdownButtonFormField<T>(
        value: value,
        isDense: true,
        isExpanded: width != 140,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: [
          for (final e in items.entries)
            DropdownMenuItem<T>(value: e.key, child: Text(e.value)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  String _daysModeLabel(String m) {
    switch (m) {
      case 'weekdays':
        return 'Weekdays';
      case 'weekends':
        return 'Weekends';
      case 'custom':
        return 'Custom';
      default:
        return 'Every day';
    }
  }
}
