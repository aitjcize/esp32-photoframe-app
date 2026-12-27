/// New firmware on its way into a frame.
class FirmwareUpdate {
  const FirmwareUpdate({required this.percent, this.restarting = false});

  final int percent;

  /// Installed: the frame starts again with it, and doesn't answer meanwhile
  final bool restarting;

  /// From what GET /api/ota/status answers; null when nothing is installing
  static FirmwareUpdate? of(Map<String, dynamic> status) =>
      switch (status['state']) {
        'downloading' || 'installing' => FirmwareUpdate(
          percent: ((status['progress_percent'] as num?)?.toInt() ?? 0).clamp(
            0,
            100,
          ),
        ),
        'success' => const FirmwareUpdate(percent: 100, restarting: true),
        _ => null,
      };

  @override
  bool operator ==(Object other) =>
      other is FirmwareUpdate &&
      other.percent == percent &&
      other.restarting == restarting;

  @override
  int get hashCode => Object.hash(percent, restarting);
}
