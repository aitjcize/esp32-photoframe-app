import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/server_sources.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import 'account_screen.dart';

/// The accounts the server gets photos and calendars from.
class AccountsScreen extends StatefulWidget {
  const AccountsScreen({super.key});

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  List<ServerConnection>? _accounts;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final all = await _server.use(at: _address, (c) => c.connections());
      if (mounted) setState(() => _accounts = all);
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  Future<void> _open(AccountScreen screen) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => screen),
    );
    if (mounted) await _load();
  }

  Future<void> _add() async {
    final source = await chooseNewSource(context);
    if (source != null && mounted) {
      await _open(AccountScreen.add(source: source));
    }
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: const Text('Accounts')),
    floatingActionButton: _accounts == null || _error != null
        ? null
        : FloatingActionButton.extended(
            onPressed: _add,
            icon: const Icon(Icons.add),
            label: const Text('Add account'),
          ),
    body: _error != null
        ? LoadProblem(_error!, onRetry: _load)
        : _accounts == null
        ? const Center(child: CircularProgressIndicator())
        : _accounts!.isEmpty
        ? const Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'Add one for your server to get photos from.',
                textAlign: TextAlign.center,
              ),
            ),
          )
        : ListView(
            // Room for the button
            padding: const EdgeInsets.only(bottom: 88),
            children: [for (final account in _accounts!) _tile(account)],
          ),
  );

  Widget _tile(ServerConnection account) {
    final kind = ServerSources.kindOf(account.source);
    return ListTile(
      title: Text(account.name.isEmpty ? kind : account.name),
      subtitle: Text(
        [
          if (account.name.isNotEmpty && account.name != kind) kind,
          account.connected ? 'Connected' : 'Not connected',
        ].join(', '),
        style: account.connected
            ? null
            : TextStyle(color: Theme.of(context).colorScheme.error),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _open(AccountScreen(account: account)),
    );
  }
}
