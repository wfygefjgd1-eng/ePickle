import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/translator.dart';
import '../utils/http_headers.dart';

class VideoCard extends StatefulWidget {
  final VideoItem item;
  final VoidCallback onTap;
  final VideoLayout layout;
  final bool live;
  final Widget Function(VideoItem)? coverBuilder;
  final bool portrait;
  final bool translateTitle;

  /// Optional lazy duration resolver for sites whose list HTML has no
  /// duration badge. Called when [item.duration] is '-'.
  final Future<String?> Function(VideoItem item)? resolveDuration;

  const VideoCard({
    super.key,
    required this.item,
    required this.onTap,
    this.resolveDuration,
    this.layout = VideoLayout.original,
    this.live = false,
    this.coverBuilder,
    this.portrait = false,
    this.translateTitle = false,
  });

  @override
  State<VideoCard> createState() => _VideoCardState();
}

class _VideoCardState extends State<VideoCard> {
  String? _translatedTitle;

  Future<void> _translateVisibleTitle() async {
    final item = widget.item;
    if (!widget.translateTitle ||
        widget.live ||
        !Translator.needsTranslation(item.title)) {
      return;
    }
    final translator = context.read<Translator?>();
    if (translator == null) return;
    bool current() =>
        mounted &&
        widget.translateTitle &&
        !widget.live &&
        widget.item.url == item.url &&
        widget.item.title == item.title;
    try {
      final value = await translator.visibleTitleToZh(
        item.title,
        isCurrent: current,
      );
      if (current() && value.isNotEmpty && value != item.title) {
        setState(() => _translatedTitle = value);
      }
    } catch (_) {
      // A missing translation leaves the original title on this card.
    }
  }

  String? _resolvedDuration;
  Object? _durationRequest;

  @override
  void initState() {
    super.initState();
    _maybeResolveDuration();
    unawaited(_translateVisibleTitle());
  }

  @override
  void didUpdateWidget(covariant VideoCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.title != widget.item.title ||
        oldWidget.live != widget.live ||
        oldWidget.translateTitle != widget.translateTitle) {
      _translatedTitle = null;
      unawaited(_translateVisibleTitle());
    }
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.duration != widget.item.duration ||
        (oldWidget.resolveDuration == null) !=
            (widget.resolveDuration == null)) {
      _resolvedDuration = null;
      _durationRequest = null;
      _maybeResolveDuration();
    }
  }

  void _maybeResolveDuration() {
    final resolver = widget.resolveDuration;
    final item = widget.item;
    if (resolver == null || item.duration != '-') return;
    final request = Object();
    _durationRequest = request;
    unawaited(() async {
      try {
        final label = await resolver(item);
        if (!mounted || !identical(_durationRequest, request)) return;
        if (label != null && label.isNotEmpty && label != '-') {
          setState(() => _resolvedDuration = label);
        }
      } catch (_) {
        // Keep the '-' placeholder; the service negative-caches the miss so
        // a rebuild does not retry the same page.
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final duration = _resolvedDuration ?? item.duration;
    final label = widget.live || duration == '-' || duration.trim().isEmpty
        ? item.badge
        : duration;
    final colors = Theme.of(context).colorScheme;
    final grid = widget.layout == VideoLayout.grid;
    final old = widget.layout == VideoLayout.original;
    final title = Text(
      _translatedTitle ?? item.title,
      maxLines: grid ? 2 : 3,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.onSurface,
        fontSize: grid || old ? 14 : 15,
        height: 1.3,
        fontWeight: old ? FontWeight.w400 : FontWeight.w500,
      ),
    );
    return RepaintBoundary(
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: grid
            ? EdgeInsets.zero
            : EdgeInsets.symmetric(horizontal: old ? 8 : 12, vertical: 5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        elevation: 0,
        child: InkWell(
          onTap: widget.onTap,
          child: grid
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _thumbnail(context, label)),
                    Container(
                      alignment: Alignment.topLeft,
                      height: titleHeight(MediaQuery.textScalerOf(context)),
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 7),
                      child: title,
                    ),
                  ],
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final inset = old ? 0.0 : 9.0;
                    final width = _listCoverWidth(
                      constraints.maxWidth,
                      old,
                      widget.portrait,
                    );
                    return Padding(
                      padding: EdgeInsets.all(inset),
                      child: Row(
                        crossAxisAlignment: old
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: width,
                            height: width * (widget.portrait ? 4 / 3 : .63),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(old ? 0 : 10),
                              child: _thumbnail(context, label),
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                11,
                                old ? 8 : 0,
                                old ? 10 : 2,
                                old ? 8 : 0,
                              ),
                              child: title,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }

  static double titleHeight(TextScaler scaler) =>
      (scaler.scale(14) * 2.7).ceilToDouble() + 17;

  Widget _thumbnail(BuildContext context, String? label) {
    final item = widget.item;
    final colors = Theme.of(context).colorScheme;
    final thumb = item.thumb;
    final grid = widget.layout == VideoLayout.grid;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colors.surfaceContainerHigh),
        if (widget.coverBuilder != null)
          widget.coverBuilder!(item)
        else if (thumb != null && thumb.isNotEmpty)
          CachedNetworkImage(
            imageUrl: thumb,
            httpHeaders: AppHttpHeaders.forMediaUrl(thumb, pageUrl: item.url),
            fit: BoxFit.cover,
            memCacheWidth: grid ? 400 : 260,
            fadeInDuration: const Duration(milliseconds: 130),
            errorWidget: (_, _, _) =>
                Icon(Icons.broken_image_outlined, color: colors.outline),
          )
        else
          Icon(
            Icons.play_circle_outline_rounded,
            color: colors.outline,
            size: 32,
          ),
        if (item.score?.isNotEmpty == true)
          Positioned(top: 6, right: 6, child: _badge(item.score!)),
        if (widget.live)
          Positioned(left: 6, top: 6, child: _badge('直播', live: true)),
        if (label != null && label.isNotEmpty)
          Positioned(
            left: 5,
            right: 5,
            bottom: 5,
            child: Align(
              alignment: Alignment.bottomRight,
              child: FittedBox(fit: BoxFit.scaleDown, child: _badge(label)),
            ),
          ),
      ],
    );
  }

  Widget _badge(String label, {bool live = false}) => DecoratedBox(
    decoration: BoxDecoration(
      color: live ? const Color(0xFFD91946) : const Color(0xC9000000),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler: TextScaler.noScaling,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11.5,
          height: 1.2,
          fontWeight: FontWeight.w600,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ),
  );
}

/// Directory and search use the same layout and keep their own paging logic.
class VideoResults extends StatefulWidget {
  const VideoResults({
    super.key,
    required this.items,
    required this.onOpen,
    this.footer = const SizedBox.shrink(),
    this.preview = false,
    this.controller,
    this.live = false,
    this.coverBuilder,
    this.portrait = false,
    this.translateTitle = false,
    this.resolveDuration,
    this.bottomPadding = 12,
  });

  final List<VideoItem> items;
  final ValueChanged<int> onOpen;
  final Widget footer;

  /// A horizontally paged group inside the search overview.
  final bool preview;
  final ScrollController? controller;
  final bool live;
  final Widget Function(VideoItem)? coverBuilder;
  final bool portrait;
  final bool translateTitle;
  final Future<String?> Function(VideoItem)? resolveDuration;
  final double bottomPadding;

  @override
  State<VideoResults> createState() => _VideoResultsState();
}

class _VideoResultsState extends State<VideoResults> {
  ScrollController? _ownController;
  ScrollController get _scroll =>
      widget.controller ?? (_ownController ??= ScrollController());
  ({int columns, double stride})? _geometry;

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  // A pixel offset in the grid refers to a different video in the list.
  // Anchor on the first visible row when changing presentation or rotating.
  void _rememberGeometry(int columns, double stride) {
    final previous = _geometry;
    final next = (columns: columns, stride: stride);
    _geometry = next;
    if (previous == null || previous == next || !_scroll.hasClients) return;
    final offset = _scroll.offset;
    if (offset <= 6) return;
    final index = ((offset - 6) / previous.stride).floor() * previous.columns;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _geometry != next || !_scroll.hasClients) return;
      final target = index < columns ? 0.0 : 6 + (index ~/ columns) * stride;
      _scroll.jumpTo(target.clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    final layout = context.select<AppSettings?, VideoLayout>(
      (settings) => settings?.appearance.videos ?? VideoLayout.original,
    );
    final scale = MediaQuery.textScalerOf(context);
    final grid = layout == VideoLayout.grid;
    final old = layout == VideoLayout.original;
    Widget card(BuildContext context, int i) => VideoCard(
      item: widget.items[i],
      layout: layout,
      live: widget.live,
      coverBuilder: widget.coverBuilder,
      portrait: widget.portrait,
      translateTitle: widget.translateTitle,
      onTap: () => widget.onOpen(i),
      resolveDuration: widget.resolveDuration,
    );
    return LayoutBuilder(
      builder: (context, size) {
        const gap = 12.0;
        final width = size.maxWidth - (old ? 16 : 24);
        final minWidth = scale.scale(14) <= 18 ? 150.0 : 220.0;
        final columns = grid
            ? ((width + gap) / minWidth).floor().clamp(1, 4)
            : 1;
        final tileWidth = (width - gap * (columns - 1)) / columns;
        final double height;
        if (grid) {
          height =
              tileWidth * (widget.portrait ? 4 / 3 : .60) +
              _VideoCardState.titleHeight(scale);
        } else {
          final thumb = _listCoverWidth(width, old, widget.portrait);
          final coverHeight = thumb * (widget.portrait ? 4 / 3 : .63);
          final textHeight = scale.scale(old ? 14 : 15) * 4 + (old ? 16 : 0);
          height = math.max(coverHeight, textHeight) + (old ? 10 : 28);
        }
        if (widget.preview) {
          return _SearchCarousel(
            // Recreate the controller when rotation changes its page fraction.
            key: ValueKey((grid, columns)),
            columns: columns,
            gap: grid ? gap : 0,
            rows: grid ? 1 : 2,
            cardHeight: height,
            count: widget.items.length,
            itemBuilder: card,
          );
        }
        _rememberGeometry(columns, height + (grid ? gap : 0));
        return CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(grid ? 12 : 0, 6, grid ? 12 : 0, 0),
              sliver: grid
                  ? SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        crossAxisSpacing: gap,
                        mainAxisSpacing: gap,
                        mainAxisExtent: height,
                      ),
                      itemCount: widget.items.length,
                      itemBuilder: card,
                    )
                  : SliverFixedExtentList.builder(
                      itemExtent: height,
                      itemCount: widget.items.length,
                      itemBuilder: card,
                    ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(bottom: widget.bottomPadding),
                child: widget.footer,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A page advances one grid card or one pair of list rows. The enclosing
/// platform's PageStorageKey keeps its position when it scrolls off screen.
class _SearchCarousel extends StatefulWidget {
  const _SearchCarousel({
    super.key,
    required this.columns,
    required this.gap,
    required this.rows,
    required this.cardHeight,
    required this.count,
    required this.itemBuilder,
  });

  final int columns;
  final double gap;
  final int rows;
  final double cardHeight;
  final int count;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_SearchCarousel> createState() => _SearchCarouselState();
}

class _SearchCarouselState extends State<_SearchCarousel> {
  late final _controller = PageController(viewportFraction: 1 / widget.columns);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _page(BuildContext context, int page) {
    final start = page * widget.rows;
    final end = math.min(start + widget.rows, widget.count);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: widget.gap / 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = start; i < end; i++)
            SizedBox(
              height: widget.cardHeight,
              child: widget.itemBuilder(context, i),
            ),
        ],
      ),
    );
  }

  Widget _withProgress(BuildContext context, double width, Widget view) {
    const trackWidth = 46.0;
    const radius = Radius.circular(2);
    final colors = Theme.of(context).colorScheme;
    return Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Container(
          width: trackWidth,
          height: 3,
          decoration: BoxDecoration(
            color: colors.outlineVariant,
            borderRadius: const BorderRadius.all(radius),
          ),
        ),
        RawScrollbar(
          controller: _controller,
          interactive: false,
          thumbVisibility: true,
          thumbColor: colors.primary.withValues(alpha: .7),
          thickness: 3,
          radius: radius,
          minThumbLength: 12,
          mainAxisMargin: math.max(0, (width - trackWidth) / 2),
          // The overview already accounts for the device's safe area.
          padding: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: view,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count == 0) return const SizedBox.shrink();
    final pages = (widget.count / widget.rows).ceil();
    final canScroll = pages > widget.columns;
    final view = SizedBox(
      height: widget.cardHeight * math.min(widget.rows, widget.count),
      child: PageView.builder(
        key: PageStorageKey('preview_rows_${widget.rows}'),
        controller: _controller,
        padEnds: false,
        physics: canScroll ? null : const NeverScrollableScrollPhysics(),
        itemCount: pages,
        itemBuilder: _page,
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: widget.gap / 2),
      child: canScroll
          ? LayoutBuilder(
              builder: (context, bounds) =>
                  _withProgress(context, bounds.maxWidth, view),
            )
          : view,
    );
  }
}

double _listCoverWidth(double available, bool original, bool portrait) =>
    portrait ? 78 : (available * (original ? .40 : .39)).clamp(72.0, 152.0);
