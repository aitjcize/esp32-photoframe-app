import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import 'arrangeable.dart';
import 'dialogs.dart';

/// A page as the server draws it for [panel], in that shape. With [onPick] its
/// widgets can be tapped.
class PagePreview extends StatefulWidget {
  const PagePreview({
    super.key,
    required this.panel,
    required this.page,
    this.chosen,
    this.picked,
    this.onPick,
    this.nameOf,
    this.canPick,
    this.onProblem,
    this.onDrawn,
    this.canMove,
    this.onMove,
    this.typing = false,
  });

  final PagePanel panel;
  final ServerPage page;

  /// Its HTML is being written, and wrong most of the time
  final bool typing;

  /// A photo to show on it, as the item with that ID
  final ({int image, String item})? chosen;

  /// The ID of an item. They can be made up, but have to stay the same: the
  /// preview tapped may be of the page before its latest change.
  final String? picked;
  final ValueChanged<String>? onPick;
  final String Function(PageItem item)? nameOf;

  /// Whether there is anything to open for one; everything without this
  final bool Function(PageItem item)? canPick;

  /// Told what is wrong with the page, null once nothing is. Without it the
  /// preview says so itself.
  final ValueChanged<String?>? onProblem;

  /// Told what is on the page each time it was drawn, and what of it can't be
  /// seen for want of a size, or has too little of it
  final void Function(
    List<PageItem> items,
    List<PageItem> unseen,
    List<PageItem> cut,
  )?
  onDrawn;

  /// Whether the one with an ID can be dragged to where another is
  final bool Function(String from, String to)? canMove;
  final void Function(String from, String to)? onMove;

  @override
  State<PagePreview> createState() => _PagePreviewState();
}

class _PagePreviewState extends State<PagePreview> {
  PagePicture? _drawn;
  late Object _shown = _asked;

  /// Those the boxes of [_drawn] are of
  List<PageItem> _items = const [];
  String? _problem;
  bool _busy = false;
  int _request = 0;
  Timer? _soon;

  Object get _asked => (
    widget.panel,
    widget.chosen,
    jsonEncode([
      widget.page.layout,
      widget.page.html,
      widget.page.settings,
      widget.page.asWritten,
      for (final i in widget.page.items) i.toJson(),
    ]),
  );

  @override
  void initState() {
    super.initState();
    _draw();
  }

  @override
  void didUpdateWidget(PagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final asked = _asked;
    if (asked == _shown) return;
    _shown = asked;
    _request++;
    _soon?.cancel();
    final typing = widget.typing && widget.page.html != oldWidget.page.html;
    _soon = Timer(Duration(milliseconds: typing ? 700 : 150), _draw);
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }

  Future<void> _draw() async {
    final mine = ++_request;
    final server = context.read<ServerProvider>();
    final panel = widget.panel, page = widget.page, chosen = widget.chosen;
    String? problem;
    if (_busy == false) setState(() => _busy = true);
    try {
      // The one drawn before at once, and then as it is now
      for (var fresh = false; ; fresh = true) {
        final drawn = await server.use(
          (c) => c.previewPage(panel, page, chosen: chosen, fresh: fresh),
        );
        if (!mounted || mine != _request) return;
        setState(() {
          _drawn = drawn;
          _items = drawn.items ?? page.items;
        });
        widget.onDrawn?.call(
          _items,
          [
            for (final i in _items)
              if (drawn.unseen.contains(i.id)) i,
          ],
          [
            for (final b in drawn.boxes)
              if (b.cut) ?_items.elementAtOrNull(b.item),
          ],
        );
        if (!drawn.old || fresh) break;
      }
    } catch (e) {
      problem = reasonOf(e);
    }
    if (!mounted || mine != _request) return;
    setState(() {
      _busy = false;
      _problem = problem;
    });
    widget.onProblem?.call(problem);
  }

  Widget _spot(PagePicture drawn, PageBox box, PageItem item, Size size) {
    final scaleX = size.width / drawn.width,
        scaleY = size.height / drawn.height;
    final picked = widget.picked == item.id;
    Widget arrangeable(Widget child) => switch (widget.onMove) {
      final onMove? => Arrangeable(
        id: item.id,
        label: widget.nameOf?.call(item) ?? '',
        canMove: widget.canMove!,
        onMove: onMove,
        child: child,
      ),
      _ => child,
    };
    return Positioned(
      left: box.x * scaleX,
      top: box.y * scaleY,
      width: box.width * scaleX,
      height: box.height * scaleY,
      child: arrangeable(
        Semantics(
          button: true,
          selected: picked,
          label: 'Edit ${widget.nameOf?.call(item) ?? ''}',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onPick!(item.id),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: picked
                    ? Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 3,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final drawn = _drawn;
    final says = drawn?.boxes
        .map((b) => b.text.trim())
        .where((t) => t.isNotEmpty)
        .join(', ');
    return AspectRatio(
      aspectRatio: shapeOf(widget.panel),
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFFD9DCDA)),
            if (drawn != null)
              Image.memory(
                drawn.jpeg,
                fit: BoxFit.fill,
                gaplessPlayback: true,
                semanticLabel: says!.isEmpty ? 'How the page looks' : says,
              ),
            if (drawn != null && widget.onPick != null)
              for (final one in drawn.boxes)
                if (_items.elementAtOrNull(one.item) case final item?
                    when widget.canPick?.call(item) ?? true)
                  _spot(drawn, one, item, box.biggest),
            if (_busy)
              const Align(
                alignment: Alignment.topCenter,
                child: LinearProgressIndicator(
                  minHeight: 3,
                  semanticsLabel: 'Drawing the page',
                ),
              ),
            if (_problem case final problem?
                when widget.onProblem == null && drawn == null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    problem,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF5F6663)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A preview that stays in view with what can be changed on it: above the
/// options, or beside them where there is room.
class PageStage extends StatelessWidget {
  const PageStage({
    super.key,
    required this.preview,
    this.note,
    required List<Widget> this.slivers,
    this.scrollKey,
  }) : options = null;

  /// With options that scroll by themselves, or don't.
  const PageStage.above({
    super.key,
    required this.preview,
    this.note,
    required Widget this.options,
  }) : slivers = null,
       scrollKey = null;

  final Widget preview;
  final Widget? note;
  final Widget? options;

  /// The options of one that is as large however little room there is: it
  /// stays at the top of what scrolls.
  final List<Widget>? slivers;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth > 720;
      final stage = Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Flexible(
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x40000000),
                      blurRadius: 10,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: preview,
              ),
            ),
            ?note,
          ],
        ),
      );
      final slivers = this.slivers;
      if (slivers != null && !wide) {
        return CustomScrollView(
          key: scrollKey,
          slivers: [
            PinnedHeaderSliver(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.3,
                  ),
                  child: Center(heightFactor: 1, child: stage),
                ),
              ),
            ),
            ...slivers,
          ],
        );
      }
      final options =
          this.options ?? CustomScrollView(key: scrollKey, slivers: slivers!);
      return wide
          ? Row(
              children: [
                Expanded(flex: 2, child: options),
                Expanded(flex: 3, child: Center(child: stage)),
              ],
            )
          : Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * 0.42),
                  child: stage,
                ),
                Expanded(child: options),
              ],
            );
    },
  );
}
