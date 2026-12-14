import 'package:flutter/material.dart';

import '../services/source_catalog.dart';

/// Scrolls only the selected tag into view, including selections made from the
/// full directory. The results keep an independent scroll position.
class TagNavigation extends StatefulWidget {
  const TagNavigation({
    super.key,
    required this.tags,
    required this.selected,
    required this.horizontal,
    required this.onSelect,
    required this.onBrowse,
  });
  final List<SiteTag> tags;
  final String? selected;
  final bool horizontal;
  final ValueChanged<SiteTag> onSelect;
  final VoidCallback onBrowse;

  @override
  State<TagNavigation> createState() => _TagNavigationState();
}

class _TagNavigationState extends State<TagNavigation> {
  final _controller = ScrollController(keepScrollOffset: false);
  final _offsets = <double>[];
  double? _font;
  Size? _screen;
  bool _pendingReveal = false;

  @override
  void didUpdateWidget(TagNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tags != widget.tags ||
        oldWidget.horizontal != widget.horizontal) {
      _offsets.clear();
    }
    if (oldWidget.selected != widget.selected) _reveal();
  }

  // Keep an offset table for direct jumps from the full directory, even
  // when the target chip has never been built. Long labels get wider chips.
  void _updateExtents(double font, Size screen) {
    if (font == _font && _screen == screen && _offsets.isNotEmpty) return;
    _font = font;
    _screen = screen;
    _offsets
      ..clear()
      ..add(widget.horizontal ? 9 : 4);
    for (final tag in widget.tags) {
      final double extent;
      if (widget.horizontal) {
        final units = tag.label.runes.fold<double>(
          0,
          (sum, rune) => sum + (rune < 128 ? .7 : 1),
        );
        extent = (units * font + 34).clamp(68, screen.width * .68);
      } else {
        extent = 40 + font * 2.45;
      }
      _offsets.add(_offsets.last + extent);
    }
    _reveal();
  }

  void _reveal() {
    if (_pendingReveal) return;
    _pendingReveal = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingReveal = false;
      if (!mounted || !_controller.hasClients) return;
      final index = widget.tags.indexWhere((t) => t.id == widget.selected);
      if (index < 0) return;
      final position = _controller.position;
      final start = _offsets[index];
      final end = _offsets[index + 1];
      if (start >= position.pixels &&
          end <= position.pixels + position.viewportDimension) {
        return;
      }
      final offset = ((start + end - position.viewportDimension) / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if (MediaQuery.disableAnimationsOf(context) ||
          (offset - position.pixels).abs() > 2 * position.viewportDimension) {
        _controller.jumpTo(offset);
      } else {
        _controller.animateTo(
          offset,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final horizontal = widget.horizontal;
    final font = MediaQuery.textScalerOf(context).scale(14);
    _updateExtents(font, MediaQuery.sizeOf(context));
    final tags = ListView.custom(
      controller: _controller,
      scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
      padding: horizontal
          ? const EdgeInsets.symmetric(horizontal: 9)
          : EdgeInsets.only(
              top: 4,
              bottom: MediaQuery.viewPaddingOf(context).bottom + 12,
            ),
      semanticChildCount: widget.tags.length,
      itemExtentBuilder: (i, _) =>
          i < widget.tags.length ? _offsets[i + 1] - _offsets[i] : null,
      childrenDelegate: _TagChildren(
        (context, i) {
          final tag = widget.tags[i];
          final selected = widget.selected == tag.id;
          final ink = selected ? colors.onPrimary : colors.onSurfaceVariant;
          return Padding(
            padding: horizontal
                ? const EdgeInsets.fromLTRB(4, 4, 4, 4)
                : const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Semantics(
              selected: selected,
              button: true,
              child: Material(
                color: selected
                    ? colors.primary
                    : horizontal
                    ? colors.surface
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(horizontal ? 24 : 14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('tag_${tag.id}'),
                  onTap: () => widget.onSelect(tag),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (!horizontal) ...[
                        Icon(
                          selected ? tag.iconSelected : tag.icon,
                          size: 21,
                          color: ink,
                        ),
                        const SizedBox(height: 3),
                      ],
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          tag.label,
                          textAlign: TextAlign.center,
                          maxLines: horizontal ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: horizontal ? 14 : 12.5,
                            height: 1.2,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
        childCount: widget.tags.length,
        extent: _offsets.last - _offsets.first,
      ),
    );
    if (!horizontal) {
      final width = (MediaQuery.sizeOf(context).width * .23).clamp(78.0, 128.0);
      return SizedBox(width: width, child: tags);
    }
    return SizedBox(
      height: (font * 1.3 + 32).clamp(52.0, 90.0),
      child: Row(
        children: [
          Expanded(child: tags),
          IconButton(
            tooltip: '搜索标签',
            onPressed: widget.onBrowse,
            icon: const Icon(Icons.grid_view_rounded, size: 22),
            color: colors.primary,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

/// The default estimate extrapolates from visible chips. A run of short
/// labels at the start would make a jump to the final chip stop too early.
class _TagChildren extends SliverChildBuilderDelegate {
  _TagChildren(
    super.builder, {
    required super.childCount,
    required this.extent,
  });
  final double extent;

  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}

/// Search the complete directory without losing the current results.
class TagChooser extends StatefulWidget {
  const TagChooser({super.key, required this.tags, required this.selected});
  final List<SiteTag> tags;
  final String? selected;

  @override
  State<TagChooser> createState() => _TagChooserState();
}

class _TagChooserState extends State<TagChooser> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final font = MediaQuery.textScalerOf(context).scale(14);
    final query = _search.text.trim().toLowerCase();
    final matches = query.isEmpty
        ? widget.tags
        : widget.tags
              .where(
                (tag) =>
                    tag.label.toLowerCase().contains(query) ||
                    tag.id.toLowerCase().contains(query),
              )
              .toList();
    final search = TextField(
      key: const ValueKey('tag_search'),
      controller: _search,
      onChanged: (_) => setState(() {}),
      textInputAction: TextInputAction.search,
      onSubmitted: (_) {
        if (matches.length == 1) Navigator.pop(context, matches.single);
      },
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search_rounded),
        hintText: '搜索标签',
        isDense: true,
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                icon: const Icon(Icons.cancel, size: 19),
                onPressed: () => setState(_search.clear),
              ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: FractionallySizedBox(
        heightFactor: keyboard > 0 ? 1 : .84,
        child: LayoutBuilder(
          builder: (context, size) {
            final compact = size.maxHeight < 170 && size.maxWidth >= 460;
            return Column(
              children: [
                if (size.maxHeight > 320) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(
                      color: colors.outline.withValues(alpha: .36),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 10, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              const Flexible(
                                child: Text(
                                  '全部标签',
                                  style: TextStyle(
                                    fontSize: 21,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${matches.length}',
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('取消'),
                        ),
                      ],
                    ),
                  ),
                ],
                Expanded(
                  child: Flex(
                    direction: compact ? Axis.horizontal : Axis.vertical,
                    children: [
                      SizedBox(
                        width: compact ? size.maxWidth * .45 : null,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            !compact && size.maxHeight <= 320 ? 8 : 0,
                            compact ? 0 : 16,
                            0,
                          ),
                          child: search,
                        ),
                      ),
                      Expanded(
                        child: matches.isEmpty
                            ? Center(
                                child: Text(
                                  '没有匹配的标签',
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              )
                            : GridView.builder(
                                key: ValueKey(query),
                                padding: EdgeInsets.fromLTRB(
                                  16,
                                  compact ? 4 : 14,
                                  16,
                                  24 + MediaQuery.paddingOf(context).bottom,
                                ),
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                gridDelegate:
                                    SliverGridDelegateWithMaxCrossAxisExtent(
                                      maxCrossAxisExtent: font > 18 ? 200 : 130,
                                      mainAxisExtent: font * 2.6 + 16,
                                      mainAxisSpacing: 9,
                                      crossAxisSpacing: 9,
                                    ),
                                itemCount: matches.length,
                                itemBuilder: (_, i) {
                                  final tag = matches[i];
                                  final active = tag.id == widget.selected;
                                  return Semantics(
                                    selected: active,
                                    button: true,
                                    child: Material(
                                      color: active
                                          ? colors.primary
                                          : colors.surface,
                                      borderRadius: BorderRadius.circular(14),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () =>
                                            Navigator.pop(context, tag),
                                        child: Center(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                            ),
                                            child: Text(
                                              tag.label,
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 14,
                                                height: 1.22,
                                                color: active
                                                    ? colors.onPrimary
                                                    : colors.onSurface,
                                                fontWeight: active
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
