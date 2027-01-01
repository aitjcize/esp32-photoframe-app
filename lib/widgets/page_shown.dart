import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import 'dialogs.dart';
import 'page_preview.dart';

/// The page a frame or schedule shows, with what it has there. Read anew when
/// that changes.
class PageShown extends StatefulWidget {
  const PageShown({
    super.key,
    required this.frame,
    required this.page,
    required this.spots,
    required this.onChange,
  });

  final ServerFrame frame;
  final int? page;
  final Spots spots;

  /// Null while it can't be changed
  final VoidCallback? onChange;

  @override
  State<PageShown> createState() => _PageShownState();
}

class _PageShownState extends State<PageShown> {
  PagesData? _data;
  bool _old = false;
  String? _error;
  int _load = 0;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(PageShown oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The frame is another object each time it was read: the page may have
    // changed since too
    if (oldWidget.page != widget.page ||
        !identical(oldWidget.frame, widget.frame)) {
      _read();
    }
  }

  Future<void> _read() async {
    final mine = ++_load;
    PagesData? data;
    String? error;
    try {
      data = await context.read<ServerProvider>().use(PagesData.load);
    } catch (e) {
      error = reasonOf(e);
    }
    if (!mounted || mine != _load) return;
    setState(() {
      _error = error;
      _old = error == null && data == null;
      if (error == null) _data = data;
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = _data, page = data?.page(widget.page);
    final theme = Theme.of(context);
    if (_error case final error?) return LoadProblem(error, onRetry: _read);
    if (_old) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(oldServerPages, textAlign: TextAlign.center),
        ),
      );
    }
    if (data == null) return const Center(child: CircularProgressIndicator());
    final unfinished =
        page != null && data.kit.unfinished(page, widget.spots).isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
        child: Column(
          spacing: 16,
          children: [
            if (page == null)
              Text(
                'No page is chosen yet.',
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              )
            else ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: Material(
                  elevation: 3,
                  child: PagePreview(
                    panel:
                        panelOf(widget.frame) ??
                        panelsOf(const []).values.first,
                    page: data.kit.onPage(page, widget.spots),
                  ),
                ),
              ),
              Text(page.name, style: theme.textTheme.titleMedium),
              if (unfinished)
                Text(
                  'Not everything on it is set up yet.',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
            ],
            FilledButton.tonal(
              onPressed: widget.onChange,
              child: Text(page == null ? 'Choose a page' : 'Change'),
            ),
          ],
        ),
      ),
    );
  }
}
