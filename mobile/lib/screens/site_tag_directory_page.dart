import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/feed_list_cache.dart';
import '../services/generic_site_api.dart';
import '../services/huangguo_api.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/site_tag_feed.dart';
import '../services/source_catalog.dart';
import '../services/translator.dart';
import '../services/xvideos_api.dart';
import '../utils/playback_helpers.dart';
import '../widgets/huangguo_cover.dart';
import '../widgets/mirror_picker.dart';
import '../widgets/site_logo.dart';
import '../widgets/tag_navigation.dart';
import '../widgets/video_card.dart';
import 'search_feed_screen.dart';
import 'video_feed_screen.dart';

/// Paged results with switchable horizontal and sidebar tag navigation.
class SiteTagDirectoryPage extends StatefulWidget {
  const SiteTagDirectoryPage({super.key, required this.site});
  final SiteDef site;

  @override
  State<SiteTagDirectoryPage> createState() => _SiteTagDirectoryPageState();
}

class _SiteTagDirectoryPageState extends State<SiteTagDirectoryPage> {
  final _scroll = ScrollController();
  SiteTag? _selected;
  final _items = <VideoItem>[];
  Set<String> _seen = {};
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _page = 0;
  int _generation = 0;
  String? _error;

  List<SiteTag> get _tags {
    if (widget.site.directoryTags.isNotEmpty) return widget.site.directoryTags;
    return widget.site.kind == SiteKind.live
        ? SourceCatalog.chaturbateDirectoryTags
        : SourceCatalog.vodDirectoryTags;
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    // 站点直接进入分类目录，首帧自动加载第一个标签。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selected != null) return;
      final tags = _tags;
      if (tags.isEmpty) return;
      unawaited(_select(tags.first));
    });
  }

  @override
  void dispose() {
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || _scroll.position.extentAfter > 360) return;
    _loadMore();
  }

  Future<void> _select(SiteTag tag) async {
    final api = context.read<GenericSiteApi>();
    final generation = ++_generation;
    setState(() {
      _selected = tag;
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _page = 0;
      _items.clear();
      _seen = {};
      _error = null;
    });
    try {
      final cacheKey = 'directory_${widget.site.id}_${tag.id}';
      final cached = FeedListCache.take(cacheKey);
      FeedListCache.clear(cacheKey);
      final raw = cached?.sourcePage == 1
          ? cached!.items
          : await _fetchItems(api, tag, page: 1, exclude: const {});
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(raw);
        _seen.addAll(raw.map((item) => item.viewkey));
        _page = 1;
        _hasMore = raw.isNotEmpty;
        _loading = false;
        if (raw.isEmpty) {
          _error = '\u6682\u65e0\u53ef\u64ad\u653e\u7684\u5185\u5bb9';
        }
      });
      // 切标签后新列表下一帧才挂载；keepScrollOffset 会把上一个标签的
      // 偏移恢复给它 —— 帧后强制回顶。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation || !_scroll.hasClients) {
          return;
        }
        _scroll.jumpTo(0);
      });
      if (raw.isNotEmpty && widget.site.kind != SiteKind.live) {
        unawaited(_translateRange(0, generation));
      }
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = PlaybackHelpers.friendlyError(e);
      });
    }
  }

  Future<void> _loadMore() async {
    final tag = _selected;
    if (tag == null || _loading || _loadingMore || !_hasMore) return;
    final api = context.read<GenericSiteApi>();
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final raw = await _fetchItems(api, tag, page: _page + 1, exclude: _seen);
      if (!mounted || generation != _generation) return;
      final addedStart = _items.length;
      setState(() {
        _items.addAll(raw.where((item) => _seen.add(item.viewkey)));
        _page++;
        _hasMore = _items.length > addedStart;
        _loadingMore = false;
      });
      if (_hasMore && widget.site.kind != SiteKind.live) {
        unawaited(_translateRange(addedStart, generation));
      }
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingMore = false;
        // Keep _hasMore: a transient error must NOT mislabel the end of the
        // list — the next scroll simply retries.
      });
    }
  }

  Future<void> _translateRange(int start, int generation) async {
    if (widget.site.kind == SiteKind.live) return;
    if (start < 0 || start >= _items.length) return;
    try {
      // Collect by index instead of sublist(): every load-more re-translates
      // the tail, so copying the tail per page would be O(n²).
      final titles = <String>[
        for (var i = start; i < _items.length; i++) _items[i].title,
      ];
      final translated = await context.read<Translator>().batchEnToZh(
        titles,
        isCurrent: () => mounted && generation == _generation,
      );
      if (!mounted || generation != _generation) return;
      if (!translated.asMap().entries.any(
        (entry) => entry.value.isNotEmpty && entry.value != titles[entry.key],
      )) {
        return;
      }
      setState(() {
        for (var i = 0; i < translated.length; i++) {
          final idx = start + i;
          if (idx >= _items.length) break;
          final zh = translated[i];
          if (zh.isEmpty || zh == _items[idx].title) continue;
          _items[idx] = _items[idx].copyWith(title: zh);
        }
      });
    } catch (_) {}
  }

  Future<List<VideoItem>> _fetchItems(
    GenericSiteApi api,
    SiteTag tag, {
    required int page,
    required Set<String> exclude,
  }) => SiteTagFeed(
    generic: api,
    phub: context.read<PhubApi>(),
    xvideos: context.read<XvideosApi>(),
    mitao: context.read<MitaoApi>(),
    huangguo: context.read<HuangGuoApi>(),
  ).fetch(widget.site, tag, page: page, exclude: exclude);

  /// fangsung 列表卡没有时长角标，卡片按需回查详情页 + HLS 清单。
  Future<String?> Function(VideoItem)? get _durationResolver {
    if ((widget.site.parserId ?? widget.site.id) != 'fangsung') return null;
    final api = context.read<GenericSiteApi>();
    return (item) => api.resolveFeedDuration(widget.site, item);
  }

  SearchSource get _playbackSource =>
      switch (widget.site.parserId ?? widget.site.id) {
        'pornhub' => SearchSource.ph,
        'xvideos' => SearchSource.x,
        'mitao' => SearchSource.zhong,
        'huangguo' => SearchSource.huangguo,
        _ => SearchSource.generic,
      };

  Future<void> _chooseTag() async {
    final selected = await showModalBottomSheet<SiteTag>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TagChooser(tags: _tags, selected: _selected?.id),
    );
    if (!mounted || selected == null) return;
    _selectIfChanged(selected);
  }

  void _selectIfChanged(SiteTag tag) {
    if (tag.id != _selected?.id || _error != null) unawaited(_select(tag));
  }

  @override
  Widget build(BuildContext context) {
    final style = context.select<AppSettings?, Appearance?>(
      (s) => s?.appearance,
    );
    final horizontal = style?.tags == TagLayout.horizontal;
    final grid = style?.videos == VideoLayout.grid;
    final colors = Theme.of(context).colorScheme;
    final navigation = TagNavigation(
      tags: _tags,
      selected: _selected?.id,
      horizontal: horizontal,
      onSelect: _selectIfChanged,
      onBrowse: _chooseTag,
    );
    final results = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selected != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, size) {
                      final scaler = MediaQuery.textScalerOf(context);
                      return Row(
                        children: [
                          Flexible(
                            child: Text(
                              _selected!.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          if (_items.isNotEmpty &&
                              size.maxWidth > scaler.scale(136)) ...[
                            const SizedBox(width: 8),
                            Text(
                              '${_items.length} 条',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
                if (style != null)
                  IconButton(
                    tooltip: grid ? '切换图文列表' : '切换视频网格',
                    onPressed: () => context.read<AppSettings>().setAppearance(
                      style.copyWith(
                        videos: grid ? VideoLayout.list : VideoLayout.grid,
                      ),
                    ),
                    icon: Icon(
                      grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                      size: 22,
                    ),
                  ),
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : () => _select(_selected!),
                  icon: const Icon(Icons.refresh_rounded, size: 22),
                ),
              ],
            ),
          ),
        Expanded(child: _buildResults()),
      ],
    );
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        titleSpacing: 4,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SiteLogo(
              site: widget.site,
              size: 27,
              local: style?.home != HomeLayout.original,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                widget.site.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (!horizontal)
            IconButton(
              tooltip: '搜索标签',
              onPressed: _chooseTag,
              icon: const Icon(Icons.search),
            ),
          IconButton(
            icon: const Icon(Icons.language),
            tooltip: '切换域名',
            onPressed: () => showMirrorPickerSheet(context, widget.site),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: horizontal
            ? Column(
                children: [
                  navigation,
                  Expanded(child: results),
                ],
              )
            : Row(
                children: [
                  navigation,
                  const VerticalDivider(width: 1),
                  Expanded(child: results),
                ],
              ),
      ),
    );
  }

  Widget _buildResults() {
    if (_loading || _selected == null) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    final colors = Theme.of(context).colorScheme;
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 36, color: colors.outline),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => _select(_selected!),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final drama = (widget.site.parserId ?? widget.site.id) == 'huangguo';
    return VideoResults(
      items: _items,
      portrait: drama,
      coverBuilder: drama ? huangGuoCover : null,
      controller: _scroll,
      live: widget.site.kind == SiteKind.live,
      onOpen: _openPlayer,
      bottomPadding: 18 + MediaQuery.viewPaddingOf(context).bottom,
      resolveDuration: _durationResolver,
      footer: Padding(
        padding: const EdgeInsets.all(12),
        child: Center(
          child: _loadingMore
              ? const CircularProgressIndicator.adaptive()
              : _hasMore
              ? TextButton(onPressed: _loadMore, child: const Text('加载更多'))
              : Text(
                  '已没有更多内容',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
        ),
      ),
    );
  }

  // 双击防抖：同一卡片压栈两次会让第一次返回"看起来没反应"。
  bool _navLock = false;

  Future<void> _openPlayer(int index) async {
    if (_navLock) return;
    _navLock = true;
    try {
      final items = List<VideoItem>.from(_items);
      if (widget.site.kind == SiteKind.live) {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => VideoFeedScreen(
              site: widget.site,
              tagId: _selected?.id,
              initialItems: items,
              initialIndex: index,
              autoStart: true,
            ),
          ),
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SearchFeedScreen(
            items: items,
            source: _playbackSource,
            initialIndex: index,
            title: widget.site.name,
            site: widget.site,
            // Keep the directory paged while the player feed is open: without
            // this the feed stops at the first page even though the directory
            // still has more pages to offer.
            onLoadMore: () async {
              if (!mounted) return const <VideoItem>[];
              // Route through _loadMore so the in-flight flag and generation
              // guard stay authoritative. A parallel duplicate fetch would
              // request the same page twice and race _hasMore.
              final oldLength = _items.length;
              await _loadMore();
              if (!mounted) return const <VideoItem>[];
              // _loadMore appends only; return the appended tail.
              if (_items.length <= oldLength) return const <VideoItem>[];
              return _items.sublist(oldLength);
            },
          ),
        ),
      );
    } finally {
      _navLock = false;
    }
  }
}
