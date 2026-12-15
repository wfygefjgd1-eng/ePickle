import 'package:flutter/material.dart';

import '../services/source_catalog.dart';
import 'site_logo.dart';

typedef SearchPlatform = ({SiteDef site, int count, bool busy, bool failed});

/// The overview stays within reach, even after selecting the last platform.
class SearchPlatformBar extends StatefulWidget {
  const SearchPlatformBar({
    super.key,
    required this.platforms,
    required this.selected,
    required this.onSelect,
  });

  final List<SearchPlatform> platforms;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  State<SearchPlatformBar> createState() => _SearchPlatformBarState();
}

class _SearchPlatformBarState extends State<SearchPlatformBar> {
  final _selected = GlobalKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  Size? _size;

  @override
  void didUpdateWidget(SearchPlatformBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _revealSelection();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    if (_size != size) _revealSelection();
    _size = size;
  }

  void _revealSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = _selected.currentContext?.findRenderObject();
      final duration = MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 180);
      if (target != null) {
        _scroll.position.ensureVisible(
          target,
          alignment: .5,
          duration: duration,
          curve: Curves.easeOut,
        );
      } else if (widget.selected == null) {
        if (duration == Duration.zero) {
          _scroll.jumpTo(0);
        } else {
          _scroll.animateTo(0, duration: duration, curve: Curves.easeOut);
        }
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    FocusScope.of(context).unfocus();
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return FractionallySizedBox(
          heightFactor: .72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '选择平台',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    0,
                    16,
                    16 + MediaQuery.viewPaddingOf(context).bottom,
                  ),
                  itemCount: widget.platforms.length,
                  itemBuilder: (_, i) {
                    final site = widget.platforms[i].site;
                    final active = widget.selected == site.id;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Material(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(14),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          key: ValueKey('pick_search_${site.id}'),
                          selected: active,
                          leading: SiteLogo(site: site, size: 32, local: true),
                          title: Text(
                            site.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: active
                              ? Icon(Icons.check_rounded, color: colors.primary)
                              : null,
                          onTap: () => Navigator.pop(context, site.id),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
    if (id != null && mounted) widget.onSelect(id);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final backdrop = Theme.of(context).scaffoldBackgroundColor;
    final count = widget.platforms.fold(0, (n, p) => n + p.count);
    Widget chip(
      String label,
      String? id,
      int count, {
      bool busy = false,
      bool failed = false,
    }) {
      final active = id == widget.selected;
      final ink = active ? colors.onPrimary : colors.onSurface;
      final secondary = active ? colors.onPrimary : colors.onSurfaceVariant;
      return Semantics(
        key: id != null && active ? _selected : null,
        selected: active,
        button: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Material(
            color: active ? colors.primary : colors.surface,
            borderRadius: BorderRadius.circular(22),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey('search_filter_${id ?? 'all'}'),
              onTap: () => widget.onSelect(id),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .33,
                      ),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: ink,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (busy && count == 0)
                      Icon(
                        Icons.more_horiz_rounded,
                        size: 18,
                        color: secondary,
                        semanticLabel: '搜索中',
                      )
                    else if (failed && count == 0)
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: active ? ink : colors.error,
                        semanticLabel: '搜索失败',
                      )
                    else
                      Text(
                        '$count',
                        style: TextStyle(
                          fontSize: 13,
                          color: secondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.4,
      child: Row(
        children: [
          const SizedBox(width: 9),
          chip('全部', null, count),
          Expanded(
            child: Stack(
              children: [
                SingleChildScrollView(
                  key: const ValueKey('search_filter_scroll'),
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 3, right: 12),
                  child: Row(
                    children: [
                      for (final p in widget.platforms)
                        chip(
                          p.site.name,
                          p.site.id,
                          p.count,
                          busy: p.busy,
                          failed: p.failed,
                        ),
                    ],
                  ),
                ),
                // Soften clipped labels next to the two fixed controls.
                for (final left in [true, false])
                  Positioned(
                    left: left ? 0 : null,
                    right: left ? null : 0,
                    width: left ? 6 : 15,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: left
                                ? Alignment.centerLeft
                                : Alignment.centerRight,
                            end: left
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            colors: [backdrop, backdrop.withValues(alpha: 0)],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '选择平台',
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            onPressed: _choose,
          ),
        ],
      ),
    );
  }
}

class SearchGroupHeading extends StatelessWidget {
  const SearchGroupHeading({
    super.key,
    required this.site,
    required this.count,
    required this.onTap,
  });

  final SiteDef site;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: InkWell(
        key: ValueKey('search_group_${site.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 50),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                SiteLogo(site: site, local: true, size: 26),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    site.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '$count 条',
                  style: TextStyle(fontSize: 14, color: colors.primary),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.primary,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
