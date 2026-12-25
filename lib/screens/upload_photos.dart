import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import '../services/photo_upload.dart';

/// Stores [photos] on the open frame, in an album the user picks, [album]
/// first. Returns the one they went to, null if none did.
Future<String?> uploadPhotos(
  BuildContext context,
  List<XFile> photos, {
  String? album,
}) async {
  final provider = context.read<DeviceProvider>();
  final albums = provider.albums.map((a) => a.name).toList();
  final target = albums.length < 2
      ? albums.firstOrNull ?? 'Default'
      : await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text('Save ${photos.length} photos to'),
            children: [
              for (final name in [
                if (albums.contains(album)) album!,
                ...albums.where((name) => name != album),
              ])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, name),
                  child: Text(name),
                ),
            ],
          ),
        );
  if (target == null || !context.mounted) return null;
  final saved = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UploadDialog(provider, photos, target),
  );
  return (saved ?? 0) > 0 ? target : null;
}

/// Makes and sends the photos one by one. Pops how many were saved.
class _UploadDialog extends StatefulWidget {
  const _UploadDialog(this.provider, this.photos, this.album);

  final DeviceProvider provider;
  final List<XFile> photos;
  final String album;

  @override
  State<_UploadDialog> createState() => _UploadDialogState();
}

class _UploadDialogState extends State<_UploadDialog> {
  int _tried = 0;
  int _saved = 0;
  final _unreadable = <String>[];

  /// Why it stopped before the last one
  String? _problem;
  bool _stop = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final provider = widget.provider;
    final api = provider.apiClient;
    final info = provider.systemInfo;
    for (final photo in widget.photos) {
      if (_stop || !mounted) break;
      if (api == null || !identical(provider.apiClient, api)) {
        _problem = 'the frame is not connected';
        break;
      }
      final panel = provider.panel;
      final MadePhoto made;
      try {
        made = await makePhoto(
          await photo.readAsBytes(),
          panel: panel,
          settings: provider.processingSettings,
          nativeWidth: info?.displayWidth ?? panel.width,
          nativeHeight: info?.displayHeight ?? panel.height,
        );
      } catch (e) {
        debugPrint('Could not read ${photo.name}: $e');
        _unreadable.add(photo.name);
        if (mounted) setState(() => _tried++);
        continue;
      }
      if (_stop || !mounted) break;
      try {
        await storePhoto(api, widget.album, photo.name, made);
      } catch (e) {
        // Full, asleep or away: so it would be for the rest
        _problem = '$e';
        break;
      }
      _saved++;
      if (mounted) setState(() => _tried++);
    }
    if (!mounted) return;
    if (_problem == null && _unreadable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(switch (_saved) {
            0 => 'No photos saved',
            1 => 'Saved 1 photo in ${widget.album}',
            _ => 'Saved $_saved photos in ${widget.album}',
          }),
        ),
      );
      return Navigator.pop(context, _saved);
    }
    setState(() => _done = true);
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.photos.length;
    final problem = _problem;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(
          _done ? 'Saved $_saved of $all photos' : 'Saving in ${widget.album}',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            if (!_done) ...[
              Text(
                _stop
                    ? 'Stopping after this one…'
                    : '${(_tried + 1).clamp(1, all)} of $all',
              ),
              LinearProgressIndicator(value: _tried / all),
            ],
            if (_done && problem != null) Text('Stopped: $problem'),
            if (_done && _unreadable.isNotEmpty)
              Text(
                'Not readable as photos: ${_unreadable.take(5).join(', ')}'
                '${_unreadable.length > 5 ? ' and '
                          '${_unreadable.length - 5} more' : ''}',
              ),
          ],
        ),
        actions: [
          _done
              ? FilledButton(
                  onPressed: () => Navigator.pop(context, _saved),
                  child: const Text('OK'),
                )
              : TextButton(
                  onPressed: _stop ? null : () => setState(() => _stop = true),
                  child: const Text('Stop'),
                ),
        ],
      ),
    );
  }
}
