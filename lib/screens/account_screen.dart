import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/one_at_a_time.dart';
import '../services/server_client.dart';
import '../services/server_sources.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';

/// The photo sources that can be added, with what the server needs for them.
const photoSources = {
  'immich': 'Your own Immich server',
  'nextcloud_memories': 'Photos on your Nextcloud, with the Memories app',
  'synology_photos': 'Photos on your Synology NAS',
  'google_photos': 'Photos you choose from your Google account',
  'unsplash': 'Free photos of topics you choose',
  'pexels': 'Free photos of topics you choose',
};

/// Opens [url] in the browser, or says that it couldn't.
Future<bool> openInBrowser(BuildContext context, Uri url) async {
  var opened = false;
  try {
    opened = await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('Could not open the browser: $e');
  }
  if (!opened && context.mounted) say(context, 'Open $url in a browser.');
  return opened;
}

/// Asks for a source to add. Null for none.
Future<String?> chooseNewSource(BuildContext context) =>
    showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(
                'Add photos from',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            for (final MapEntry(:key, :value) in photoSources.entries)
              ListTile(
                title: Text(ServerSources.kindOf(key)),
                subtitle: Text(value),
                onTap: () => Navigator.pop(context, key),
              ),
          ],
        ),
      ),
    );

/// How the server gets at a photo source: adds an account there, or changes
/// one. Pops with the account it added.
class AccountScreen extends StatefulWidget {
  AccountScreen({super.key, required ServerConnection this.account})
    : source = account.source;
  const AccountScreen.add({super.key, required this.source}) : account = null;

  final ServerConnection? account;
  final String source;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;
  late final String _kind = ServerSources.kindOf(widget.source);

  late ServerConnection? _account = widget.account;
  final _name = TextEditingController();
  late final _url = TextEditingController(text: _text('url'));
  late final _user = TextEditingController(text: _text('account'));
  final _secret = TextEditingController();
  final _code = TextEditingController();
  late bool _anyCertificate = _config['skip_cert'] == true;

  bool _busy = false;
  bool _askCode = false;
  String? _error;

  /// The server keeps an account's settings whole
  final _inTurn = OneAtATime();

  /// Settings on their way there
  final _chosen = Choices();

  /// Counts tries to connect: one that was given up leaves the next alone
  int _attempt = 0;

  /// Counts sign-ins in the browser: only the last is waited for
  int _login = 0;

  Map<String, dynamic> get _config => {...?_account?.config, ..._chosen.values};
  String _text(String key) => _config[key] as String? ?? '';
  bool get _adding => widget.account == null;

  bool get _isTopics => const {'unsplash', 'pexels'}.contains(widget.source);
  bool get _isGoogle => widget.source.startsWith('google_');
  bool get _isNextcloud => widget.source == 'nextcloud_memories';
  bool get _isSynology => widget.source == 'synology_photos';
  bool get _hasSecret => switch (widget.source) {
    'synology_photos' => _config['has_password'] == true,
    _ => _config['has_api_key'] == true,
  };

  @override
  void dispose() {
    _login++;
    for (final c in [_name, _url, _user, _secret, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<T> _use<T>(Future<T> Function(ServerClient) action) =>
      _server.use(at: _address, action);

  Future<T> _save<T>(Future<T> Function(ServerClient) change) =>
      _inTurn(() => _use(change));

  /// Leaves nothing behind of an account that never worked.
  void _left() {
    final account = _account;
    if (!_adding || account == null) return;
    unawaited(
      _use((c) => c.deleteConnection(account)).catchError((Object e) {
        debugPrint('Removing the unfinished account: $e');
      }),
    );
  }

  /// Said even if it is the usual one: a try before may have had another
  String get _typedName {
    final name = _name.text.trim();
    return name.isEmpty ? _kind : name;
  }

  /// People type `nas.local:5001`, the server wants all of it
  String get _typedUrl {
    final url = _url.text.trim();
    return url.isEmpty || url.contains('://') ? url : 'http://$url';
  }

  bool get _complete =>
      (_isTopics || _typedUrl.isNotEmpty) &&
      (!_isSynology || _user.text.trim().isNotEmpty) &&
      (_isNextcloud || _hasSecret || _secret.text.isNotEmpty);

  /// Saves what was typed and has the server try it.
  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    final attempt = ++_attempt;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _account = await _save(
        (c) => c.saveConnection(
          account: _account,
          source: widget.source,
          name: _adding ? _typedName : null,
          config: {
            if (!_isTopics) 'url': _typedUrl,
            if (_isSynology) ...{
              'account': _user.text.trim(),
              'password': _secret.text,
              'skip_cert': _anyCertificate,
            } else if (!_isNextcloud)
              'api_key': _secret.text.trim(),
          },
        ),
      );
      if (!mounted) return _left();
      if (attempt != _attempt) return;
      if (_isNextcloud && !await _signIn()) return;
      final tested = await _use(
        (c) => c.testConnection(_account!, code: _code.text.trim()),
      );
      if (!mounted || attempt != _attempt) return;
      _account = tested;
      if (_adding) return Navigator.pop(context, _account);
      _secret.clear();
      _code.clear();
      say(context, 'Connected to $_kind');
      setState(() => _askCode = false);
    } catch (e) {
      if (!mounted || attempt != _attempt) return;
      final why = reasonOf(e);
      final code = _isSynology
          ? RegExp(r'login failed with code: (\d+)').firstMatch(why)?.group(1)
          : null;
      setState(() {
        _askCode |= const {'403', '404', '406'}.contains(code);
        _error = switch (code) {
          '400' => 'Wrong account or password.',
          '403' || '406' => 'This account also needs a code to sign in.',
          '404' => 'This code is wrong or too old.',
          _ => why,
        };
      });
    } finally {
      if (mounted && attempt == _attempt) setState(() => _busy = false);
    }
  }

  /// Signs in at the Nextcloud, in the browser. False if that was given up.
  Future<bool> _signIn() async {
    final login = ++_login;
    final url = Uri.tryParse(await _use((c) => c.nextcloudLogin(_account!)));
    if (!mounted || login != _login) return false;
    if (url == null || !url.hasScheme) {
      throw const ServerException('It gave no address to sign in at.');
    }
    await openInBrowser(context, url);
    while (mounted && login == _login) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted || login != _login) return false;
      final ({String state, String error}) now;
      try {
        now = await _use((c) => c.nextcloudLoginState(_account!));
      } on ServerException catch (e) {
        // The phone may have been away from the WiFi in the browser
        if (e.status == null) continue;
        rethrow;
      }
      if (now.state == 'done') return mounted && login == _login;
      if (now.state != 'pending') {
        throw ServerException(
          now.error.isEmpty ? 'Signing in did not finish.' : now.error,
        );
      }
    }
    return false;
  }

  void _giveUp() => setState(() {
    _login++;
    _attempt++;
    _busy = false;
  });

  /// Saves one setting at once.
  Future<void> _set(String key, Object value) async {
    late final Object change;
    setState(() => change = _chosen.add({key: value}));
    try {
      _account = await _save(
        (c) => c.saveConnection(account: _account, config: {key: value}),
      );
    } catch (e) {
      if (mounted) say(context, 'Not saved: ${reasonOf(e)}');
    }
    _chosen.done(change);
    if (mounted) setState(() {});
  }

  Future<void> _rename() async {
    final name = await askText(
      context,
      title: 'Name of this account',
      label: 'Name',
      initial: _account!.name,
    );
    if (name == null || !mounted) return;
    await _do(
      (_) async => _account = await _save(
        (c) => c.saveConnection(account: _account, name: name),
      ),
    );
  }

  /// Runs [action], saying why if it fails. Whether it didn't.
  Future<bool> _do(Future<void> Function(ServerClient) action) async {
    setState(() => _busy = true);
    try {
      await _use(action);
      return true;
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    final done = await _do((c) => c.endConnection(_account!));
    if (done && mounted) {
      say(context, 'Your server is signed out of $_kind');
      Navigator.pop(context);
    }
  }

  Future<void> _clear() async {
    final sure = await confirm(
      context,
      title: 'Delete the copied photos?',
      text:
          'Your PhotoFrame server deletes its copies. Those at $_kind stay, '
          'and the next sync copies them again.',
      yes: 'Delete',
    );
    if (!sure || !mounted) return;
    final done = await _do((c) => c.clearConnection(_account!));
    if (done && mounted) say(context, 'Deleted');
  }

  Future<void> _remove() async {
    final sure = await confirm(
      context,
      title: 'Remove ${_account!.name}?',
      text:
          'Your PhotoFrame server forgets this account and deletes the photos '
          'it has of it. Those at $_kind stay.',
      yes: 'Remove',
    );
    if (!sure || !mounted) return;
    final done = await _do((c) => c.deleteConnection(_account!));
    if (done && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (popped, result) {
      if (popped && result == null) _left();
    },
    child: PageScaffold(
      appBar: AppBar(title: Text(_adding ? 'Add $_kind' : _account!.name)),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (!_isGoogle) _connection() else if (_adding) _onTheWeb(),
          if (!_adding) ...[
            if (_isGoogle)
              SettingsGroup(
                title: 'Account',
                children: [
                  ListTile(
                    title: Text(
                      _account!.connected
                          ? _text('email').isEmpty
                                ? 'Signed in'
                                : _text('email')
                          : 'Not signed in',
                    ),
                    subtitle: const Text(
                      "Google only lets you sign in on your server's web page",
                    ),
                    trailing: const Icon(Icons.open_in_new),
                    onTap: () => openInBrowser(context, _address!),
                  ),
                ],
              ),
            if (!_isGoogle) _syncing(),
            SettingsGroup(
              title: 'This account',
              children: [
                ListTile(
                  title: const Text('Name'),
                  subtitle: Text(_account!.name),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _busy ? null : _rename,
                ),
                if (_account!.connected &&
                    (_isGoogle || _isNextcloud || _isSynology))
                  ListTile(
                    title: const Text('Sign out'),
                    subtitle: const Text('Keeps the photos copied so far'),
                    onTap: _busy ? null : _signOut,
                  ),
                if (widget.source != 'google_calendar')
                  ListTile(
                    title: const Text('Delete the copied photos'),
                    onTap: _busy ? null : _clear,
                  ),
                ListTile(
                  title: Text(
                    'Remove this account',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  onTap: _busy ? null : _remove,
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );

  /// Google only returns to an address it was told of, which the app's isn't.
  Widget _onTheWeb() => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        const Text(
          "Google only lets you sign in on your server's web page. Add the "
          'account there, under Photos. Then come back to choose photos here.',
        ),
        FilledButton(
          onPressed: () => openInBrowser(context, _address!),
          child: const Text('Open the web page'),
        ),
      ],
    ),
  );

  Widget _field(
    TextEditingController text,
    String label, {
    String? hint,
    String? help,
    bool secret = false,
    TextInputType? keyboard,
    TextCapitalization capitals = TextCapitalization.none,
  }) => TextField(
    controller: text,
    enabled: !_busy,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: !secret,
    keyboardType: keyboard,
    textCapitalization: capitals,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: help,
      helperMaxLines: 3,
      border: const OutlineInputBorder(),
    ),
  );

  Widget _connection() {
    final keeps = _hasSecret ? 'Set. Leave it empty to keep it.' : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          if (_adding)
            _field(
              _name,
              'Name (optional)',
              hint: _kind,
              help: 'To tell it from others, such as "Home" or "Mom\'s photos"',
              capitals: TextCapitalization.sentences,
            ),
          if (!_isTopics)
            _field(
              _url,
              '$_kind address',
              hint: switch (widget.source) {
                'immich' => 'http://192.168.1.10:2283',
                'nextcloud_memories' => 'https://cloud.example.com',
                _ => 'https://192.168.1.10:5001',
              },
              help: 'As your PhotoFrame server reaches it',
              keyboard: TextInputType.url,
            ),
          if (_isSynology) ...[
            _field(_user, 'Account'),
            _field(_secret, 'Password', secret: true, help: keeps),
            if (_askCode)
              _field(
                _code,
                'Code from your authenticator app',
                keyboard: TextInputType.number,
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Skip certificate verification'),
              subtitle: const Text(
                'For a NAS with a certificate of its own. Less secure.',
              ),
              value: _anyCertificate,
              onChanged: _busy
                  ? null
                  : (on) => setState(() => _anyCertificate = on),
            ),
          ] else if (!_isNextcloud)
            _field(
              _secret,
              'API key',
              secret: true,
              help:
                  keeps ??
                  switch (widget.source) {
                    'immich' =>
                      'Create one in Immich, in your account settings',
                    'unsplash' => 'Free from unsplash.com/developers',
                    _ => 'Free from pexels.com/api',
                  },
            ),
          if (_isNextcloud)
            Text(
              _busy && _login > 0
                  ? 'Sign in and grant access in your browser, then come back '
                        'here.'
                  : _text('username').isNotEmpty
                  ? 'Signed in as ${_text('username')}.'
                  : 'Your browser opens to sign in at your Nextcloud. Your '
                        'PhotoFrame server gets a password of its own.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          if (_error case final error?)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          FilledButton(
            onPressed: _busy || !_complete ? null : _connect,
            child: Text(
              _busy
                  ? 'Connecting…'
                  : _isNextcloud
                  ? _account?.connected == true
                        ? 'Sign in again'
                        : 'Sign in'
                  : _account?.connected == true
                  ? 'Save and test'
                  : 'Connect',
            ),
          ),
          if (_busy && _isNextcloud && _login > 0)
            TextButton(onPressed: _giveUp, child: const Text('Cancel')),
        ],
      ),
    );
  }

  static const _intervals = {
    15: 'Every 15 minutes',
    30: 'Every 30 minutes',
    60: 'Every hour',
    180: 'Every 3 hours',
    360: 'Every 6 hours',
    720: 'Every 12 hours',
    1440: 'Every day',
  };

  Widget _syncing() {
    final auto = _config['auto_sync_enabled'] == true;
    final every = (_config['auto_sync_interval_minutes'] as num?)?.toInt();
    return SettingsGroup(
      title: 'Syncing photos',
      children: [
        SwitchListTile(
          title: const Text('Sync automatically'),
          value: auto,
          onChanged: _busy ? null : (on) => _set('auto_sync_enabled', on),
        ),
        if (auto)
          ListTile(
            title: const Text('How often'),
            trailing: DropdownButton<int>(
              value: every ?? 60,
              underline: const SizedBox.shrink(),
              items: [
                for (final MapEntry(:key, :value) in {
                  ..._intervals,
                  if (!_intervals.containsKey(every ?? 60))
                    every!: 'Every $every minutes',
                }.entries)
                  DropdownMenuItem(value: key, child: Text(value)),
              ],
              onChanged: _busy
                  ? null
                  : (v) {
                      if (v != null) _set('auto_sync_interval_minutes', v);
                    },
            ),
          ),
        if (_config.containsKey('memory_mode'))
          ListTile(
            title: const Text('Memory years'),
            subtitle: const Text('For the Memories album, if you sync it'),
            trailing: SizedBox(
              width: 190,
              child: DropdownButton<String>(
                value: _config['memory_mode'] == 'latest' ? 'latest' : 'all',
                isExpanded: true,
                underline: const SizedBox.shrink(),
                items: [
                  for (final (value, title) in const [
                    ('all', 'All years'),
                    ('latest', 'Most recent year only'),
                  ])
                    DropdownMenuItem(
                      value: value,
                      child: Text(title, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy ? null : (v) => _set('memory_mode', v!),
              ),
            ),
          ),
        if (_isTopics)
          SwitchListTile(
            title: const Text('Randomize results'),
            subtitle: const Text('Not only the most popular photos'),
            value: _config['randomize_results'] == true,
            onChanged: _busy ? null : (on) => _set('randomize_results', on),
          ),
      ],
    );
  }
}
