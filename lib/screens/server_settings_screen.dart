import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/one_at_a_time.dart';
import '../services/server_client.dart';
import '../widgets/dialogs.dart';
import '../widgets/open_in_browser.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';

/// A text among the server's settings.
class ServerField {
  const ServerField(
    this.key,
    this.label, {
    this.secret = false,
    this.hint,
    this.help,
    this.url = false,
  });

  /// As the server calls it
  final String key;
  final String label;

  /// It never tells one, only whether it has one.
  final bool secret;
  final String? hint;
  final String? help;
  final bool url;
}

/// Changes some of the server's own settings, which concern every frame.
class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({
    super.key,
    required this.title,
    required this.text,
    required this.fields,
    this.check,
    this.more,
    this.builtIn,
  });

  /// The keys for the services that make pictures
  const ServerSettingsScreen.ai({super.key})
    : title = 'AI generation',
      text =
          'With an API key of OpenAI or Google Gemini, your server makes '
          'pictures for your frames and for Create. One is enough.',
      fields = const [
        ServerField('openai_api_key', 'OpenAI API key', secret: true),
        ServerField('google_api_key', 'Google Gemini API key', secret: true),
      ],
      check = null,
      builtIn = null,
      more = null;

  const ServerSettingsScreen.homeAssistant({super.key})
    : title = 'Home Assistant',
      text =
          'Your pages can show charts, values, calendars, to-do lists and '
          'cameras of Home Assistant. With the ESP32 PhotoFrame integration '
          'there, you can also control your frames in Home Assistant, and your '
          'server wakes sleeping ones through its Bluetooth proxies.',
      fields = const [
        ServerField(
          'home_assistant_url',
          'Home Assistant address',
          hint: 'http://homeassistant.local:8123',
          url: true,
        ),
        ServerField(
          'home_assistant_token',
          'Access token',
          secret: true,
          help:
              'Create a long-lived one in Home Assistant, in your profile '
              'under Security.',
        ),
      ],
      check = _checkHomeAssistant,
      builtIn = 'home_assistant_app',
      more = _homeAssistantGuide;

  static Widget _homeAssistantGuide(
    BuildContext context,
    Map<String, dynamic> settings,
    void Function(Map<String, String>) save,
  ) => Center(
    child: TextButton(
      onPressed: () => openInBrowser(
        context,
        Uri.parse(
          'https://github.com/aitjcize/esp32-photoframe-server/blob/main/docs/HOME_ASSISTANT.md',
        ),
      ),
      child: const Text('How to set it up'),
    ),
  );

  const ServerSettingsScreen.address({super.key})
    : title = 'Server URL for frames',
      text =
          'Where your frames get their pictures. Only needed if they reach '
          'your server at another address than this phone, for example over '
          'Tailscale.',
      fields = const [
        ServerField(
          'device_image_base_url',
          'Server URL',
          hint: 'http://192.168.1.10:9607',
          help: 'Leave it empty if they reach it like this phone does',
          url: true,
        ),
      ],
      check = null,
      builtIn = null,
      more = null;

  const ServerSettingsScreen.telegram({super.key})
    : title = 'Telegram',
      text =
          'Send photos to a Telegram bot of yours to add them to the gallery, '
          'and show them on your frames. Create the bot with @BotFather.',
      fields = const [
        ServerField('telegram_bot_token', 'Telegram bot token', secret: true),
        ServerField(
          'telegram_allowed_chat_ids',
          'Allowed chats',
          help:
              'IDs of the chats whose photos the bot takes, with commas between '
              'them',
        ),
      ],
      check = null,
      builtIn = null,
      more = _telegramMore;

  final String title;
  final String text;
  final List<ServerField> fields;

  /// Has the server try them, once saved. Returns what to say if it works.
  final Future<String> Function(ServerClient)? check;

  /// The server's word for having this without any settings
  final String? builtIn;

  /// Settings that are chosen rather than typed
  final Widget Function(
    BuildContext,
    Map<String, dynamic> settings,
    void Function(Map<String, String>) save,
  )?
  more;

  static Future<String> _checkHomeAssistant(ServerClient client) async {
    await client.checkHomeAssistant();
    return 'Connected: pages can show it, and it can wake frames';
  }

  static Widget _telegramMore(
    BuildContext context,
    Map<String, dynamic> settings,
    void Function(Map<String, String>) save,
  ) => settings['has_telegram_bot_token'] == true
      ? _TelegramPhotos(settings, save)
      : const SizedBox.shrink();

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;
  late final _texts = {
    for (final f in widget.fields) f.key: TextEditingController(),
  };

  /// As the server has them, null until it told
  Map<String, dynamic>? _saved;

  /// Those on their way there, in turn: the last choice is what stays
  final _chosen = Choices();
  final _inTurn = OneAtATime();

  Map<String, dynamic>? get _settings => switch (_saved) {
    null => null,
    final saved => {...saved, ..._chosen.values},
  };

  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final text in _texts.values) {
      text.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      // Not from before a choice that is saved by then
      final settings = await _inTurn(
        () => _server.use(at: _address, (c) => c.settings()),
      );
      if (!mounted) return;
      setState(() => _saved = {...settings});
      for (final f in widget.fields) {
        _texts[f.key]!.text = f.secret ? '' : settings[f.key] as String? ?? '';
      }
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  bool _isSet(ServerField field) => _settings!['has_${field.key}'] == true;

  Map<String, String> get _typed => {
    for (final f in widget.fields)
      if (_texts[f.key]!.text.trim() case final text
          when f.secret
              ? text.isNotEmpty
              : text != (_settings![f.key] as String? ?? ''))
        f.key: f.url && text.isNotEmpty && !text.contains('://')
            ? 'http://$text'
            : text,
  };

  Future<void> _save(
    Map<String, String> settings, {
    List<String> clear = const [],
  }) async {
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await _inTurn(
        () => _server.use(
          at: _address,
          (c) => c.saveSettings(settings, clear: clear),
        ),
      );
      if (mounted) await _load();
      if (mounted && widget.check == null) say(context, 'Saved');
      if (clear.isEmpty) await _check();
    } catch (e) {
      if (mounted) say(context, 'Not saved: ${reasonOf(e)}');
    }
    if (mounted) setState(() => _busy = false);
  }

  /// The choices made here show at once.
  void _choose(Map<String, String> settings) {
    late final Object change;
    setState(() => change = _chosen.add(settings));
    _inTurn(() => _server.use(at: _address, (c) => c.saveSettings(settings)))
        .then(
          (_) => _saved!.addAll(settings),
          onError: (Object e) {
            if (mounted) say(context, 'Not saved: ${reasonOf(e)}');
          },
        )
        .whenComplete(() {
          _chosen.done(change);
          if (mounted) setState(() {});
        });
  }

  Future<void> _tryIt() async {
    setState(() => _busy = true);
    await _check();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _check() async {
    final check = widget.check;
    if (check == null || !mounted) return;
    String said;
    try {
      said = await _server.use(at: _address, check);
    } catch (e) {
      said = reasonOf(e);
    }
    if (mounted) say(context, said);
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: _error != null
        ? LoadProblem(_error!, onRetry: _load)
        : _settings == null
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    Text(
                      widget.text,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (_settings![widget.builtIn] == true)
                      const Text('It already has all it needs for this.')
                    else ...[
                      for (final f in widget.fields) _field(f),
                      FilledButton(
                        onPressed: _busy || _typed.isEmpty
                            ? null
                            : () => _save(_typed),
                        child: Text(_busy ? 'Saving…' : 'Save'),
                      ),
                    ],
                    if (widget.check != null)
                      OutlinedButton(
                        onPressed: _busy ? null : _tryIt,
                        child: const Text('Check the connection'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              if (widget.more case final more?)
                more(context, _settings!, _choose),
            ],
          ),
  );

  Widget _field(ServerField f) => TextField(
    controller: _texts[f.key],
    enabled: !_busy,
    obscureText: f.secret,
    autocorrect: false,
    enableSuggestions: !f.secret,
    keyboardType: f.url ? TextInputType.url : null,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      labelText: f.label,
      hintText: f.hint,
      helperText: f.secret && _isSet(f)
          ? 'Set. Leave it empty to keep it.'
          : f.help,
      helperMaxLines: 3,
      border: const OutlineInputBorder(),
      suffixIcon: f.secret && _isSet(f)
          ? IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Remove the ${f.label}',
              onPressed: _busy
                  ? null
                  : () async {
                      final sure = await confirm(
                        context,
                        title: 'Remove the ${f.label}?',
                        text: 'What needs it on your server stops working.',
                        yes: 'Remove',
                      );
                      if (sure && mounted) {
                        await _save(const {}, clear: [f.key]);
                      }
                    },
            )
          : null,
    ),
  );
}

/// What the server does with photos sent to its Telegram bot.
class _TelegramPhotos extends StatefulWidget {
  const _TelegramPhotos(this.settings, this.save);

  final Map<String, dynamic> settings;
  final void Function(Map<String, String>) save;

  @override
  State<_TelegramPhotos> createState() => _TelegramPhotosState();
}

class _TelegramPhotosState extends State<_TelegramPhotos> {
  List<ServerAlbum> _albums = const [];
  List<ServerFrame> _frames = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final server = context.read<ServerProvider>();
    try {
      final albums = await server.use((c) => c.allAlbums());
      final frames = await server.frames();
      if (!mounted) return;
      setState(() {
        _albums = [
          for (final a in albums)
            if (a.isGallery) a,
        ];
        _frames = frames;
      });
    } catch (e) {
      debugPrint('Albums and frames for Telegram: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.settings['telegram_album_id'] as String? ?? '';
    final push = widget.settings['telegram_push_enabled'] == 'true';
    final frames = {
      for (final id
          in (widget.settings['telegram_target_device_id'] as String? ?? '')
              .split(','))
        ?int.tryParse(id.trim()),
    };
    return SettingsGroup(
      title: 'Photos sent to the bot',
      children: [
        ListTile(
          title: const Text('Upload to album'),
          trailing: DropdownButton<String>(
            value: _albums.any((a) => '${a.id}' == album) ? album : '',
            underline: const SizedBox.shrink(),
            items: [
              const DropdownMenuItem(value: '', child: Text('None')),
              for (final a in _albums)
                DropdownMenuItem(value: '${a.id}', child: Text(a.name)),
            ],
            onChanged: (v) => widget.save({'telegram_album_id': v ?? ''}),
          ),
        ),
        SwitchListTile(
          title: const Text('Show them on frames at once'),
          value: push,
          onChanged: (on) => widget.save({'telegram_push_enabled': '$on'}),
        ),
        if (push)
          for (final f in _frames)
            CheckboxListTile(
              title: Text(f.name.isEmpty ? f.host : f.name),
              value: frames.contains(f.id),
              onChanged: (on) => widget.save({
                'telegram_target_device_id':
                    (on == true
                            ? {...frames, f.id}
                            : ({...frames}..remove(f.id)))
                        .join(','),
              }),
            ),
      ],
    );
  }
}
