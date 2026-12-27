import 'epaper/panel.dart';

/// What a picture for a frame is asked for with, kept for when it sleeps.
class FramePanel {
  const FramePanel({
    required this.width,
    required this.height,
    required this.portrait,
    this.displayType = '',
  });

  /// In pixels, in either order
  final int width;
  final int height;

  /// Whether it hangs upright
  final bool portrait;
  final String displayType;

  bool get grayscale => grayLevelsOf(displayType) != null;

  factory FramePanel.fromJson(Map<String, dynamic> json) => FramePanel(
    width: json['width'] as int,
    height: json['height'] as int,
    portrait: json['portrait'] as bool,
    displayType: json['display_type'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'width': width,
    'height': height,
    'portrait': portrait,
    'display_type': displayType,
  };
}
