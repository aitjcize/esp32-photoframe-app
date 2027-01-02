import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/api_client.dart';
import '../services/cron.dart';
import '../services/server_client.dart';
import '../services/server_schedules.dart';
import '../services/stored_settings.dart';
import 'rotation_schedule_screen.dart';

/// Without an answer the server may have it all the same
String _notStored(Object error) =>
    error is ServerException && error.status == null
    ? 'Your server did not confirm the change: ${error.message}'
    : 'Not saved: $error';

/// Why [updateConfig] didn't save on the frame. Without an answer the frame
/// may have the change all the same.
String describeNotSaved(Object error) => error is KeptOnServerException
    ? '$error'
    : error is ApiException ||
          error is FrameAsleepException ||
          error is ServerException
    ? 'Not saved: $error'
    : 'The frame did not confirm the change. Check it and try again.';

/// Saves [updates] on the frame, or on the server if that has its settings.
/// Says why when that fails, and offers to try again, unless the frame
/// refused the value.
Future<void> saveSettings(
  BuildContext context,
  DeviceProvider provider,
  Map<String, dynamic> updates,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final device = provider.device;
  Future<void> send() async {
    // The offer outlives this screen: never for another frame
    if (provider.device != device) return;
    final stored = provider.stored != null;
    final error = await provider.updateConfig(updates);
    if (error == null || !messenger.mounted) return;
    final refused =
        error is ApiException && error.statusCode == 400 ||
        error is ServerException && error.status == 400;
    final done = refused || error is KeptOnServerException;
    messenger.showSnackBar(
      SnackBar(
        content: Text(stored ? _notStored(error) : describeNotSaved(error)),
        action: provider.device == device && !done
            ? SnackBarAction(label: 'Try again', onPressed: send)
            : null,
      ),
    );
  }

  await send();
}

/// Edits the connected frame's schedules, with [toServer] turned to the
/// server's photos, and saves them.
Future<void> editSchedules(BuildContext context, {String? toServer}) async {
  final provider = context.read<DeviceProvider>();
  final server = context.read<ServerProvider?>();
  final device = provider.device;
  final address = server?.address;
  final schedules = provider.config?.rotateSchedules;
  if (schedules == null) return;
  final stored = provider.stored;
  final result = await Navigator.of(context).push<Object>(
    MaterialPageRoute(
      builder: (_) => RotationScheduleScreen(
        schedules: schedules,
        toServer: toServer,
        hasStorage: provider.systemInfo?.keepsPictures ?? true,
        // From its own hotspot the frame reaches no server
        loadServer: address == null || device == null || device.isHotspot
            ? null
            : () => server!.use(
                (client) => ServerSchedules.load(
                  client,
                  number: stored?.frameAt(address)?.id,
                  frameId:
                      stored?.frame.frameId ??
                      provider.systemInfo?.deviceId ??
                      '',
                  host: stored?.frame.host ?? device.address,
                  schedules: schedules,
                ),
              ),
      ),
    ),
  );
  if (!context.mounted) return;
  if (result is List<Map<String, dynamic>>) {
    final status = newStatusUrl(provider.config?.statusUrl, schedules, result);
    await saveSettings(context, provider, {
      'rotate_schedules': result,
      'status_url': ?status,
    });
  } else if (result is ServerScheduleEdit) {
    await _saveServerSchedules(
      context,
      provider,
      server!,
      address!,
      result,
      before: schedules,
    );
  }
}

/// Saves schedules that show the server's photos: a token for them, then the
/// frame, then the server.
Future<void> _saveServerSchedules(
  BuildContext context,
  DeviceProvider provider,
  ServerProvider server,
  Uri address,
  ServerScheduleEdit edit, {
  required List<Map<String, dynamic>> before,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final device = provider.device;
  // The offer outlives this screen, but is never for another frame
  void offer(String text, Future<void> Function() again) {
    if (!messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        action: provider.device == device
            ? SnackBarAction(label: 'Try again', onPressed: again)
            : null,
      ),
    );
  }

  var gotStatusUrl = false;
  Future<void> store({required bool onServer}) async {
    try {
      await server.use(
        at: address,
        (client) => edit.server.store(
          client,
          edit.cards,
          hasThem: onServer,
          gotStatusUrl: gotStatusUrl,
        ),
      );
    } on ServerException catch (e) {
      offer(
        '${onServer ? 'The schedules are saved' : 'The frame has the schedules'}, '
        'but your server does not know which photos they show: '
        '${e.message}',
        () => store(onServer: onServer),
      );
    }
  }

  Future<void> send() async {
    if (provider.device != device) return;
    try {
      await server.use(
        at: address,
        (client) => edit.server.prepare(client, edit.cards),
      );
    } on ServerException catch (e) {
      return offer('Not saved: ${e.message}', send);
    }
    if (provider.device != device) return;
    // By now the frame may have been opened itself
    final onServer = provider.stored != null;
    final schedules = schedulesFromCards(edit.cards);
    final status = newStatusUrl(
      provider.config?.statusUrl,
      before,
      schedules,
      shown: {
        for (final card in edit.cards)
          if (card.pick != null) card.url.trim(),
      },
      filled: edit.server.frame.statusUrlFilled,
    );
    final error = await provider.updateConfig({
      'rotate_schedules': schedules,
      'status_url': ?status,
    });
    if (onServer) {
      // Which may take the server a while: also once the page is closed
      return error == null
          ? store(onServer: true)
          : offer(_notStored(error), send);
    }
    if (error is KeptOnServerException) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('$error')));
      }
      return store(onServer: true);
    }
    gotStatusUrl = status != null && status.isNotEmpty;
    if (provider.device != device) return;
    if (error is FrameAsleepException || error is ServerException) {
      return offer('Not saved: $error', send);
    }
    // It may have them all the same. Sending them again does no harm
    if (error != null) {
      return offer('The frame did not confirm the schedules: $error', send);
    }
    await store(onServer: false);
  }

  await send();
}
