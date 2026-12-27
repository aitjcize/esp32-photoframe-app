import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/config.dart';
import '../../providers/device_provider.dart';
import '../../services/stored_settings.dart';
import '../../widgets/page_scaffold.dart';
import '../schedule_editing.dart';
import 'password_dialogs.dart';

/// A page of the open frame's settings: what keeps changes from the frame is
/// said on each, as each can have some.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.title,
    required this.children,
    this.someNeedFrame = false,
    this.bottomBar,
  });

  final String title;
  final List<Widget> Function(
    BuildContext context,
    DeviceProvider provider,
    DeviceConfig config,
  )
  children;

  /// Whether it has settings that a server may not change
  final bool someNeedFrame;
  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final config = provider.config;
    // From the server, while the frame doesn't answer. What only the frame
    // can change is shown, but not to be tapped
    final stored = provider.stored;

    return PageScaffold(
      appBar: AppBar(
        title: Text(title),
        bottom: provider.needsPassword
            ? _FrameBanner(
                icon: Icons.lock_outline,
                message:
                    'The frame wants a password. Changes here fail until it '
                    'is entered.',
                action: TextButton(
                  onPressed: () => editFramePassword(context, provider),
                  child: const Text('Enter'),
                ),
              )
            : provider.lockedOut
            ? _FrameBanner(
                icon: Icons.hourglass_top,
                message:
                    '${describeLockout(provider.lockoutWait)} Changes here '
                    'fail until then.',
              )
            : null,
      ),
      body: config == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: EdgeInsets.only(
                top: 8,
                bottom: MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                if (stored != null) _StoredNote(stored, someNeedFrame),
                ...children(context, provider, config),
              ],
            ),
      bottomNavigationBar: bottomBar,
    );
  }
}

/// The value of a setting that only the frame could tell.
const notKnownAsleep = 'Shown while the frame is awake';

/// A setting that opens something to change it. Without [onTap] it is the
/// frame's own, which has to be awake for it.
class SettingRow extends StatelessWidget {
  const SettingRow(
    this.title,
    this.value, {
    super.key,
    this.icon,
    this.maxLines,
    required this.onTap,
  });

  final String title;
  final String value;
  final IconData? icon;
  final int? maxLines;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: icon == null ? null : Icon(icon),
    title: Text(title),
    subtitle: value.isEmpty
        ? null
        : Text(
            value,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
          ),
    trailing: Icon(
      onTap == null ? Icons.bedtime_outlined : Icons.chevron_right,
    ),
    enabled: onTap != null,
    onTap: onTap,
  );
}

/// Opens [page] above the frame. [leaveFrame] closes it with the frame.
void openSettingsPage(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

/// Asks for the text of the setting [key] and saves it.
void editText(
  BuildContext context,
  DeviceProvider provider,
  String title,
  String current,
  String key,
) {
  final controller = TextEditingController(text: current);
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        decoration: const InputDecoration(border: OutlineInputBorder()),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            saveSettings(context, provider, {key: controller.text.trim()});
            Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

/// Asks for one of [options] for the setting [key] and saves it.
void pickSetting<T>(
  BuildContext context,
  DeviceProvider provider,
  String title,
  String key,
  Map<T, String> options,
) {
  showDialog(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: options.entries.map((e) {
        return SimpleDialogOption(
          onPressed: () {
            saveSettings(context, provider, {key: e.key});
            Navigator.pop(context);
          },
          child: Text(e.value),
        );
      }).toList(),
    ),
  );
}

/// Says why a frame's settings come from the server, and where changes are.
class _StoredNote extends StatelessWidget {
  const _StoredNote(this.stored, this.someNeedFrame);

  final StoredSettings stored;
  final bool someNeedFrame;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final later = stored.delivers
        ? 'when it next fetches a picture.'
        : 'only if your server can reach it when you save, as it fetches no '
              'pictures from there.';
    final (icon, text) = switch (stored.state) {
      StoredState.untouched => (
        Icons.bedtime_outlined,
        'This frame is asleep or offline. You can change the settings on your '
            'server, and the frame gets them $later',
      ),
      StoredState.saving => (Icons.sync, 'Saving…'),
      StoredState.onServer => (
        Icons.cloud_done_outlined,
        'Saved on your server. The frame gets it $later',
      ),
      StoredState.onFrame => (Icons.check, 'Saved on the frame.'),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Row(
        spacing: 12,
        children: [
          Icon(icon, color: theme.colorScheme.onSurfaceVariant),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                for (final line in [
                  text,
                  if (someNeedFrame)
                    'Those with a moon are set on the frame itself, while it '
                        'is awake.',
                ])
                  Text(
                    line,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown while the frame is refusing our requests: it wants a password we do
/// not have, or it is locked out after wrong ones. Only the gallery navigates
/// away on a 401, and Settings replaces it, so a password changed on the frame
/// while this screen is open has to be surfaced here -- otherwise every edit
/// just fails. Saving a password clears [DeviceProvider.needsPassword], and
/// the lockout clears itself once the frame answers again.
class _FrameBanner extends StatelessWidget implements PreferredSizeWidget {
  const _FrameBanner({required this.icon, required this.message, this.action});

  final IconData icon;
  final String message;
  final Widget? action;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: SizedBox(
        height: preferredSize.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Icon(icon, color: scheme.onErrorContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}
