import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/site_tag_feed.dart';
import '../services/feed_list_cache.dart';
import '../widgets/mirror_picker.dart';
import '../services/generic_site_api.dart';
import '../services/huangguo_api.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/source_catalog.dart';
import '../services/translator.dart';
import '../services/xvideos_api.dart';
import '../utils/playback_helpers.dart';
import '../widgets/site_logo.dart';
import '../widgets/video_card.dart';
import 'search_feed_screen.dart';
import 'video_feed_screen.dart';

/// Compact category directory with a persistent tag rail and paged results.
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
        if (!mounted || !_scroll.hasClients) return;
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
    var query = '';
    final selected = await showModalBottomSheet<SiteTag>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: FractionallySizedBox(
          heightFactor: .74,
          child: StatefulBuilder(
            builder: (context, update) {
              final tags = _tags
                  .where(
                    (tag) =>
                        tag.label.toLowerCase().contains(query) ||
                        tag.id.toLowerCase().contains(query),
                  )
                  .toList();
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      onChanged: (value) =>
                          update(() => query = value.trim().toLowerCase()),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: '搜索标签',
                        filled: true,
                        border: OutlineInputBorder(
                          borderSide: BorderSide.none,
                          borderRadius: BorderRadius.all(Radius.circular(14)),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: tags.isEmpty
                        ? const Center(child: Text('没有匹配的标签'))
                        : ListView.builder(
                            itemCount: tags.length,
                            itemBuilder: (_, i) => ListTile(
                              leading: Icon(tags[i].icon),
                              title: Text(tags[i].label),
                              trailing: tags[i].id == _selected?.id
                                  ? const Icon(Icons.check)
                                  : null,
                              onTap: () => Navigator.pop(sheet, tags[i]),
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (!mounted || selected == null || selected.id == _selected?.id) return;
    await _select(selected);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        automaticallyImplyLeading: true,
        actions: [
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
        title: Row(
          children: [
            SiteLogo(site: widget.site, size: 26),
            const SizedBox(width: 8),
            Expanded(child: Text('\u6807\u7b7e \u00b7 ${widget.site.name}')),
          ],
        ),
      ),
      // 标签竖排靠左、可上下滑动，右侧显示所选标签的内容。
      // （v2.8.26 恢复：v2.8.20 曾把窄屏改成顶部横排，用户要求改回。）
      body: Row(
        children: [
          SizedBox(
            width: (MediaQuery.sizeOf(context).width * .23).clamp(78.0, 128.0),
            child: _buildTagRail(),
          ),
          const VerticalDivider(width: 1, color: Colors.white10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_selected != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 12, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _selected!.label,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (_items.isNotEmpty)
                          Text(
                            '${_items.length} 条',
                            style: const TextStyle(color: Colors.white60),
                          ),
                        IconButton(
                          tooltip: '刷新',
                          onPressed: _loading
                              ? null
                              : () => _select(_selected!),
                          icon: const Icon(Icons.refresh_rounded, size: 20),
                        ),
                      ],
                    ),
                  ),
                Expanded(child: _buildResults()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTagRail() => ListView.separated(
    padding: EdgeInsets.fromLTRB(
      8,
      10,
      8,
      24 + MediaQuery.viewPaddingOf(context).bottom,
    ),
    itemCount: _tags.length,
    separatorBuilder: (_, __) => const SizedBox(height: 7),
    itemBuilder: (_, i) {
      final tag = _tags[i];
      final selected = tag.id == _selected?.id;
      final accent = Theme.of(context).colorScheme.primary;
      return InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: selected && _error == null ? null : () => _select(tag),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          constraints: const BoxConstraints(minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? accent.withValues(alpha: .2) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: .55)
                  : Colors.transparent,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                selected ? tag.iconSelected : tag.icon,
                size: 21,
                color: selected ? accent : Colors.white60,
              ),
              const SizedBox(height: 3),
              Text(
                tag.label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? accent : Colors.white70,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _buildResults() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () {
                  final tag = _selected;
                  if (tag != null) {
                    unawaited(_select(tag));
                  }
                },
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('\u91cd\u8bd5'),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_selected == null) {
      return const Center(
        child: Text(
          '\u9009\u62e9\u6807\u7b7e\u67e5\u770b\u5185\u5bb9',
          style: TextStyle(color: Colors.white54),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.only(
        top: 6,
        bottom: 24 + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: _items.length + 1,
      itemBuilder: (_, i) {
        if (i == _items.length) {
          if (_loadingMore) {
            return const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return Padding(
            padding: const EdgeInsets.all(18),
            child: Center(
              child: Text(
                _hasMore
                    ? '\u7ee7\u7eed\u4e0b\u6ed1\u52a0\u8f7d'
                    : '\u5df2\u6ca1\u6709\u66f4\u591a\u5185\u5bb9',
                style: const TextStyle(color: Colors.white38),
              ),
            ),
          );
        }
        return VideoCard(
          item: _items[i],
          onTap: () => _openPlayer(i),
          resolveDuration: _durationResolver,
        );
      },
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
