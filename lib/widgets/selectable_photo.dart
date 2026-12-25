import 'package:flutter/material.dart';

/// A photo in a grid, marked while several are being selected.
class SelectablePhoto extends StatelessWidget {
  const SelectablePhoto({
    super.key,
    required this.selecting,
    required this.selected,
    required this.child,
  });

  final bool selecting;
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selecting ? selected : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedPadding(
            duration: const Duration(milliseconds: 120),
            padding: EdgeInsets.all(selected ? 8 : 0),
            child: child,
          ),
          if (selecting)
            Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: selected ? scheme.surface : Colors.black26,
                    shape: const CircleBorder(),
                  ),
                  child: Icon(
                    selected ? Icons.check_circle : Icons.circle_outlined,
                    color: selected ? scheme.primary : Colors.white,
                    size: 24,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
