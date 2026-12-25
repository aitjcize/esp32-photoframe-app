import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../models/server.dart';
import '../services/go_date.dart';
import 'face_alignment.dart';

/// A picture as the server lays it out for [frame] with [style], with made up
/// weather and events. In the proportions of the server's renderer.go.
class StylePreview extends StatelessWidget {
  const StylePreview({
    super.key,
    required this.frame,
    required this.style,
    this.photo,
  });

  final ServerFrame frame;
  final PictureStyle style;
  final ImageProvider? photo;

  bool get _small => frame.width * frame.height < 500000;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: frame.aspectRatio,
    child: MediaQuery.withNoTextScaling(
      child: LayoutBuilder(
        builder: (context, box) {
          final unit = box.biggest.shortestSide / 100;
          if (!style.hasInfo) return _photos();
          return switch (style.layout) {
            PictureStyle.sidePanel || PictureStyle.infoStrip => _panel(
              box.biggest,
              unit,
              beside: !frame.portrait,
            ),
            _ => _overlay(unit),
          };
        },
      ),
    ),
  );

  Widget _photos() {
    final photo = this.photo;
    if (photo == null) {
      return _laidOut(
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFB9C7CF), Color(0xFF7E8F86)],
            ),
          ),
          child: SizedBox.expand(),
        ),
      );
    }
    // The photos of a collage fill their halves
    if (frame.around case final around? when !style.collage) {
      return _whole(photo, around);
    }
    return LayoutBuilder(
      builder: (context, box) {
        var Size(:width, :height) = box.biggest;
        if (style.collage) frame.portrait ? height /= 2 : width /= 2;
        return FaceAlignment(
          image: photo,
          shape: width / height,
          builder: (at) => _laidOut(
            Image(
              image: photo,
              fit: BoxFit.cover,
              alignment: at,
              width: double.infinity,
              height: double.infinity,
              errorBuilder: (_, _, _) =>
                  const ColoredBox(color: Color(0xFF9AA8A3)),
            ),
          ),
        );
      },
    );
  }

  /// All of [photo]: over a blurred copy where the server lays out the picture,
  /// else with bars in the frame's color.
  Widget _whole(ImageProvider photo, String around) {
    Widget image(BoxFit fit) => Image(
      image: photo,
      fit: fit,
      errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF9AA8A3)),
    );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (style.hasInfo)
            ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: 10,
                sigmaY: 10,
                tileMode: TileMode.clamp,
              ),
              child: image(BoxFit.cover),
            )
          else
            ColoredBox(color: around == 'black' ? Colors.black : Colors.white),
          image(BoxFit.contain),
        ],
      ),
    );
  }

  /// [one] photo, or it twice for two together.
  Widget _laidOut(Widget one) => !style.collage
      ? one
      : Flex(
          direction: frame.portrait ? Axis.vertical : Axis.horizontal,
          spacing: 2,
          children: [
            Expanded(child: one),
            Expanded(child: one),
          ],
        );

  List<(String, String)> _events(int most) => const [
    ('10:00', 'Dentist'),
    ('12:30', 'Lunch with Ada'),
    ('15:00', 'Piano lesson'),
    ('17:30', 'Football'),
    ('19:00', 'Dinner'),
    ('20:30', 'Film night'),
    ('21:00', 'Call home'),
    ('21:30', 'Water the plants'),
    ('22:00', 'Read'),
    ('22:30', 'Bed'),
  ].take(style.maxEvents > 0 ? style.maxEvents : most).toList();

  Widget _text(String text, double size, {FontWeight? weight, Color? color}) =>
      Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: size,
          height: 1.25,
          fontWeight: weight ?? FontWeight.w400,
          color: color,
          letterSpacing: 0,
        ),
      );

  Widget _photoDate(double size, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: size * 0.3,
    children: [
      Icon(Icons.photo_camera, size: size * 1.1, color: color),
      Flexible(
        child: _text(
          photoDateIn(style.dateFormat, DateTime(2024, 7, 14)),
          size,
          color: color,
        ),
      ),
    ],
  );

  Widget _overlay(double unit) {
    const white = Colors.white, soft = Color(0xE6FFFFFF);
    final second = unit * 4;
    return Stack(
      fit: StackFit.expand,
      children: [
        _photos(),
        Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            padding: EdgeInsets.fromLTRB(
              unit * 3.6,
              unit * 14.4,
              unit * 3.6,
              unit * 3.6,
            ),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x00000000),
                  Color(0x59000000),
                  Color(0x8C000000),
                ],
                stops: [0, 0.3, 1],
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: unit * 3.6,
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: unit * 1.3,
                    children: [
                      if (style.date)
                        _text(
                          todayIn(style.dateFormat, DateTime.now()),
                          unit * 6.8,
                          weight: FontWeight.w600,
                          color: white,
                        ),
                      if (style.photoDate) _photoDate(second, soft),
                      if (style.events)
                        for (final (at, what) in _events(_small ? 1 : 3))
                          _text('$at \u2014 $what', second, color: soft),
                    ],
                  ),
                ),
                if (style.weather)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Icon(Icons.wb_sunny, size: unit * 8.3, color: white),
                      _text('21.5°C  48%', second, color: white),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The photo, and beside or below it a white panel.
  Widget _panel(Size size, double unit, {required bool beside}) {
    final u = unit * (_small ? 1.13 : 1);
    final heading = u * 4.2, second = u * 2.7, gap = u * 1.8;
    // The server leaves out the events that don't fit whole
    final headed =
        (style.date ? heading * 1.25 : 0) +
        (style.photoDate ? second * 1.375 : 0);
    final sky = style.weather ? u * 8.6 : 0;
    final room =
        (beside ? size.height : size.height * 0.2) -
        u * 5.2 -
        (beside ? headed + sky + gap : max(headed, sky)) -
        gap -
        1;
    final fitting = max(0, (room / (u * 4 + gap)).floor());
    const black = Colors.black, soft = Color(0xBF000000);
    final head = [
      if (style.date || style.photoDate)
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (style.date)
              _text(
                todayIn(style.dateFormat, DateTime.now()),
                heading,
                weight: FontWeight.w600,
                color: black,
              ),
            if (style.photoDate) _photoDate(second, soft),
          ],
        ),
      if (style.weather)
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          children: [
            Icon(Icons.wb_sunny, size: u * (beside ? 5.6 : 8.6), color: black),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _text(
                    '21.5°C',
                    heading,
                    weight: FontWeight.w600,
                    color: black,
                  ),
                  _text(
                    beside ? 'Clear · 48%' : '48% humidity',
                    second,
                    color: black,
                  ),
                ],
              ),
            ),
          ],
        ),
    ];
    final info = Container(
      color: Colors.white,
      padding: EdgeInsets.all(u * 2.6),
      width: beside ? null : double.infinity,
      child: ClipRect(
        // As on the frame, what doesn't fit is left out
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap,
            children: [
              if (beside)
                ...head
              else if (head.isNotEmpty)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [for (final h in head) Flexible(child: h)],
                ),
              if (style.events) ...[
                const Divider(height: 1, thickness: 1, color: black),
                for (final (at, what) in _events(
                  _small ? 2 : (beside ? 6 : 8),
                ).take(fitting))
                  Row(
                    spacing: gap,
                    children: [
                      Flexible(
                        child: _text(
                          at,
                          second,
                          weight: FontWeight.w600,
                          color: black,
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: _text(what, u * 3.2, color: black),
                      ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!beside) {
      return Column(
        children: [
          Expanded(child: _photos()),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: max(1, size.height * 0.2)),
            child: info,
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 4, child: _photos()),
        Expanded(
          child: ColoredBox(
            color: Colors.white,
            child: Center(child: info),
          ),
        ),
      ],
    );
  }
}
