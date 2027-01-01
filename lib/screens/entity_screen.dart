import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../providers/server_provider.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import 'server_settings_screen.dart';

/// Chooses something of Home Assistant to show, or several. Pops with them.
class EntityScreen extends StatefulWidget {
  const EntityScreen({super.key, required this.setting, required this.picked});

  final WidgetSetting setting;
  final List<String> picked;

  @override
  State<EntityScreen> createState() => _EntityScreenState();
}

class _EntityScreenState extends State<EntityScreen> {
  List<HomeEntity>? _all;
  bool _connected = true;
  String? _error;
  String _search = '';

  /// In the order they are shown in
  late final _picked = [...widget.picked];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (:connected, :entities) = await context.read<ServerProvider>().use(
        (c) => c.homeEntities(widget.setting.domain),
      );
      if (!mounted) return;
      final known = {for (final e in entities) e.id};
      setState(() {
        _connected = connected;
        // With those picked that are gone
        _all = [
          for (final id in _picked)
            if (!known.contains(id)) (id: id, name: id),
          ...entities,
        ];
      });
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  void _pop() => Navigator.pop(context, [
    for (final id in _picked) _all!.firstWhere((e) => e.id == id),
  ]);

  void _tap(HomeEntity entity) {
    if (!widget.setting.multiple) {
      _picked
        ..clear()
        ..add(entity.id);
      return _pop();
    }
    setState(() {
      if (!_picked.remove(entity.id)) _picked.add(entity.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final words = _search.toLowerCase().split(RegExp(r'\s+'));
    final found = [
      for (final e in _all ?? const <HomeEntity>[])
        if (words.every('${e.name} ${e.id}'.toLowerCase().contains)) e,
    ];
    return PageScaffold(
      appBar: AppBar(
        title: Text(widget.setting.label),
        actions: [
          if (widget.setting.multiple)
            TextButton(
              onPressed: _all == null ? null : _pop,
              child: const Text('Done'),
            ),
        ],
      ),
      body: _error != null
          ? LoadProblem(_error!, onRetry: _load)
          : _all == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (!_connected)
                  ListTile(
                    leading: const Icon(Icons.home_outlined),
                    title: const Text('Connect Home Assistant'),
                    subtitle: const Text('This is shown from there'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              const ServerSettingsScreen.homeAssistant(),
                        ),
                      );
                      if (mounted) _load();
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: TextField(
                    autocorrect: false,
                    decoration: const InputDecoration(
                      hintText: 'Search',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (text) => setState(() => _search = text.trim()),
                  ),
                ),
                Expanded(
                  child: found.isEmpty
                      ? const Center(child: Text('Nothing found'))
                      : ListView.builder(
                          itemCount: found.length,
                          itemBuilder: (_, i) {
                            final e = found[i], on = _picked.contains(e.id);
                            return ListTile(
                              title: Text(e.name),
                              subtitle: e.name == e.id ? null : Text(e.id),
                              selected: on,
                              trailing: widget.setting.multiple
                                  ? Checkbox(
                                      value: on,
                                      onChanged: (_) => _tap(e),
                                    )
                                  : on
                                  ? const Icon(Icons.check)
                                  : null,
                              onTap: () => _tap(e),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
