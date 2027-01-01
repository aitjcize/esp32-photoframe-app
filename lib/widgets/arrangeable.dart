import 'package:flutter/material.dart';

/// Something to hold and drag to where another one is. Both are known by an
/// ID, so one in a list can also be dropped on a picture of them.
class Arrangeable extends StatefulWidget {
  const Arrangeable({
    super.key,
    required this.id,
    required this.label,
    required this.canMove,
    required this.onMove,
    required this.child,
  });

  final String id;

  /// What it is called while it is dragged
  final String label;
  final bool Function(String from, String to) canMove;
  final void Function(String from, String to) onMove;
  final Widget child;

  @override
  State<Arrangeable> createState() => _ArrangeableState();
}

class _ArrangeableState extends State<Arrangeable> {
  EdgeDraggingAutoScroller? _scroller;

  /// At the edge of a list, it goes on
  void _scroll(DragUpdateDetails drag) {
    if (!mounted) return; // Scrolled away, and still dragged
    final list = Scrollable.maybeOf(context);
    if (list == null) return;
    if (_scroller?.scrollable != list) {
      _scroller?.stopAutoScroll();
      _scroller = EdgeDraggingAutoScroller(list, velocityScalar: 30);
    }
    _scroller!.startAutoScrollIfNecessary(
      Rect.fromCenter(center: drag.globalPosition, width: 1, height: 64),
    );
  }

  void _stop() => _scroller?.stopAutoScroll();

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => widget.canMove(d.data, widget.id),
      onAcceptWithDetails: (d) => widget.onMove(d.data, widget.id),
      builder: (context, above, _) => LongPressDraggable<String>(
        data: widget.id,
        onDragUpdate: _scroll,
        onDragEnd: (_) => _stop(),
        delay: const Duration(milliseconds: 300),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: FractionalTranslation(
          translation: const Offset(-0.5, -1.2),
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(8),
            color: colors.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                widget.label,
                style: TextStyle(color: colors.onPrimaryContainer),
              ),
            ),
          ),
        ),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (above.isNotEmpty)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: colors.primary.withValues(alpha: 0.3),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
