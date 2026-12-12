import 'package:material_ui/material_ui.dart';

import '../theme.dart';

import '../canvas/notebook_controller.dart';
import '../canvas/page_canvas.dart';
import '../search/handwriting.dart';
import '../widgets/app_icons.dart';
import 'notebook_dialogs.dart';

enum SidebarTab { pages, bookmarks, outline, search }

/// The page sidebar: thumbnails you can reorder by dragging, bookmarks, the
/// notebook outline (titled pages), and search through typed text and
/// handwriting.
class PageSidebar extends StatefulWidget {
  const PageSidebar({super.key, required this.c, required this.assetsDir, required this.visiblePage, this.onClose});
  final NotebookController c;
  final String assetsDir;
  final int visiblePage;
  final VoidCallback? onClose;

  @override
  State<PageSidebar> createState() => _PageSidebarState();
}

class _PageSidebarState extends State<PageSidebar> {
  SidebarTab _tab = SidebarTab.pages;
  final _query = TextEditingController();

  NotebookController get c => widget.c;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _go(int i, {Rect? highlight}) {
    c.highlight = highlight;
    c.goToPage(i);
  }

  Future<void> _menu(String v, int i) async {
    switch (v) {
      case 'bookmark':
        c.toggleBookmark(i);
      case 'title':
        final t = await askText(context,
            title: 'Page title', initial: c.notebook.pages[i].title, hint: 'e.g. Chapter 3: Cells');
        if (t != null) c.setPageTitle(i, t);
      case 'duplicate':
        c.duplicatePageAt(i);
      case 'delete':
        c.deletePageAt(i);
    }
  }

  Widget _thumb(int i) {
    final p = c.notebook.pages[i];
    final current = i == widget.visiblePage;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: ValueKey(p.id),
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
      child: Column(children: [
        GestureDetector(
          onTap: () => _go(i),
          child: Stack(clipBehavior: Clip.none, children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: current ? scheme.primary : context.pal.border, width: current ? 3 : 1),
                boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 3))],
              ),
              clipBehavior: Clip.antiAlias,
              child: PagePreview(page: p, c: c, assetsDir: widget.assetsDir, width: 150),
            ),
            if (p.bookmarked)
              Positioned(
                right: 10,
                top: -2,
                child: Icon(AppIcons.bookmarked, color: const Color(0xFFE53950), size: 26),
              ),
          ]),
        ),
        const SizedBox(height: 6),
        Row(mainAxisSize: MainAxisSize.min, children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              p.title ?? '${i + 1}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: current ? FontWeight.w700 : FontWeight.w500, color: context.pal.body),
            ),
          ),
          SizedBox(
            width: 30,
            height: 26,
            child: PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              iconSize: 18,
              tooltip: 'Page ${i + 1} options',
              icon: Icon(AppIcons.more, size: 18),
              onSelected: (v) => _menu(v, i),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'bookmark', child: Text(p.bookmarked ? 'Remove bookmark' : 'Bookmark')),
                PopupMenuItem(value: 'title', child: Text(p.title == null ? 'Add to outline…' : 'Rename in outline…')),
                const PopupMenuItem(value: 'duplicate', child: Text('Duplicate page')),
                const PopupMenuItem(value: 'delete', child: Text('Delete page')),
              ],
            ),
          ),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = c.notebook.pages;
    final Widget body;
    switch (_tab) {
      case SidebarTab.pages:
        body = ReorderableListView.builder(
          buildDefaultDragHandles: false,
          itemCount: pages.length,
          onReorderItem: (from, to) => c.movePage(from, to),
          itemBuilder: (_, i) => ReorderableDelayedDragStartListener(
            key: ValueKey(pages[i].id),
            index: i,
            child: _thumb(i),
          ),
        );
      case SidebarTab.bookmarks:
        final marked = [
          for (final (i, p) in pages.indexed)
            if (p.bookmarked) i
        ];
        body = marked.isEmpty
            ? const _Empty('No bookmarks yet. Use a page\'s ⋯ menu to bookmark it.')
            : ListView(children: [for (final i in marked) _thumb(i)]);
      case SidebarTab.outline:
        final titled = [
          for (final (i, p) in pages.indexed)
            if (p.title != null) i
        ];
        body = titled.isEmpty
            ? const _Empty('Give pages a title (⋯ menu > Add to outline) to build a table of contents.')
            : ListView(children: [
                for (final i in titled)
                  ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                      child: Text('${i + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ),
                    title: Text(pages[i].title!, style: const TextStyle(fontWeight: FontWeight.w600)),
                    selected: i == widget.visiblePage,
                    onTap: () => _go(i),
                  ),
              ]);
      case SidebarTab.search:
        final hits = searchNotebook(c.notebook, _query.text);
        body = Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _query,
              autofocus: true,
              decoration: InputDecoration(
                  prefixIcon: Icon(AppIcons.search, size: 18), hintText: 'Search this notebook', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Expanded(
            child: _query.text.trim().isEmpty
                ? const _Empty('Searches typed text, page titles and your handwriting.')
                : hits.isEmpty
                    ? const _Empty('Nothing found.')
                    : ListView(children: [
                        for (final h in hits)
                          ListTile(
                            dense: true,
                            title: Text(h.snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text('Page ${h.pageIndex + 1}'),
                            onTap: () => _go(h.pageIndex, highlight: h.rect),
                          ),
                      ]),
          ),
        ]);
    }

    return Material(
      color: context.pal.panel,
      elevation: 0,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 6, 4),
          child: Row(children: [
            Text('${pages.length} pages', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const Spacer(),
            if (widget.onClose != null)
              IconButton(tooltip: 'Close sidebar', onPressed: widget.onClose, icon: Icon(AppIcons.close, size: 18)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: SegmentedButton<SidebarTab>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              ButtonSegment(value: SidebarTab.pages, icon: Icon(AppIcons.pageRows, size: 18), tooltip: 'Pages'),
              ButtonSegment(value: SidebarTab.bookmarks, icon: Icon(AppIcons.bookmark, size: 18), tooltip: 'Bookmarks'),
              ButtonSegment(value: SidebarTab.outline, icon: Icon(AppIcons.outline, size: 18), tooltip: 'Outline'),
              ButtonSegment(value: SidebarTab.search, icon: Icon(AppIcons.search, size: 18), tooltip: 'Search'),
            ],
            selected: {_tab},
            onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(child: body),
        if (_tab == SidebarTab.pages)
          Padding(
            padding: EdgeInsets.all(10),
            child: Text('Press and hold a page to drag it.', style: TextStyle(fontSize: 12, color: context.pal.faint)),
          ),
      ]),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: context.pal.faint)),
      );
}
