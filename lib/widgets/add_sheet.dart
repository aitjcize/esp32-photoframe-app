import 'package:flutter/material.dart';

/// Where a photo to add comes from
enum PhotoSource { library, camera, ai }

/// Asks where the photo to add comes from.
Future<PhotoSource?> showAddSheet(
  BuildContext context, {
  bool several = false,
  bool ai = false,
}) => showModalBottomSheet<PhotoSource>(
  context: context,
  builder: (context) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.photo_library_outlined),
          title: Text(several ? 'Choose photos' : 'Choose a photo'),
          onTap: () => Navigator.pop(context, PhotoSource.library),
        ),
        ListTile(
          leading: const Icon(Icons.photo_camera_outlined),
          title: const Text('Take a photo'),
          onTap: () => Navigator.pop(context, PhotoSource.camera),
        ),
        if (ai)
          ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: const Text('Create one with AI'),
            onTap: () => Navigator.pop(context, PhotoSource.ai),
          ),
        const SizedBox(height: 8),
      ],
    ),
  ),
);
