import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/generic_site_api.dart';
import '../services/huangguo_api.dart';
import '../services/langmei_api.dart';
import '../services/layout_settings.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/source_catalog.dart';
import '../services/translator.dart';
import '../services/xvideos_api.dart';
import '../utils/playback_helpers.dart';
import '../widgets/huangguo_cover.dart';
import '../widgets/site_logo.dart';
import '../widgets/video_card.dart';
import 'search_feed_screen.dart';

/// Multi-site search: left site tabs, right results for the selected site.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  String _lastQuery = '';
  final _queryBySite = <String, String>{};
  int _searchGen = 0;
  String? _activeSiteId;

  final Map<String, List<VideoItem>> _results = {};
  final Map<String, bool> _loading = {};
  final Map<String, String?> _error = {};
  final Map<String, int> _page = {};
  final Map<String, bool> _hasMore = {};

  static const _maxResultsPerSrc = 200;

  List<SiteDef> get _sites {
    final layout = context.read<LayoutSettings>();
    return layout.enabledVideoSites
        .where((s) => s.ready && s.searchable)
        .toList(growable: false);
  }

  String? _effectiveActiveId(List<SiteDef> sites) {
    if (sites.isEmpty) return _activeSiteId;
    if (_activeSiteId == null || !sites.any((s) => s.id == _activeSiteId)) {
      return sites.first.id;
    }
    return _activeSiteId;
  }

  @override
  void initState() {
    super.initState();
    final q = widget.initialQuery?.trim();
    if (q != null && q.isNotEmpty) {
      _controller.text = q;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runAll();
      });
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _unfocus() {
    _focus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  Future<void> _runAll() async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    _unfocus();
    final gen = ++_searchGen;
    _lastQuery = q;
    _queryBySite.clear();

    final sites = _sites;
    if (sites.isEmpty) return;

    final validatedActiveId = _effectiveActiveId(sites);
    setState(() {
      _activeSiteId = validatedActiveId;
      for (final s in sites) {
        _results[s.id] = [];
        _error[s.id] = null;
        _loading[s.id] = true;
        _page[s.id] = 1;
        _hasMore[s.id] = true;
      }
    });

    final tr = context.read<Translator>();
    final needsTranslation = tr.containsChinese(q);
    final waiting = <SiteDef>[];
    void start(SiteDef site, String query) {
      _queryBySite[site.id] = query;
      _searchOne(site, query, 1, replace: true, gen: gen);
    }

    for (final site in sites) {
      if (needsTranslation &&
          site.id != 'mitao' &&
          site.id != 'huangguo' &&
          !site.isLangmeiParser) {
        waiting.add(site);
      } else {
        start(site, q);
      }
    }
    if (waiting.isEmpty) return;
    var translated = q;
    try {
      final result = (await tr.zhToEn(q)).trim();
      if (result.isNotEmpty) translated = result;
    } catch (_) {}
    if (!mounted || gen != _searchGen) return;
    for (final site in waiting) {
      start(site, translated);
    }
  }

  Future<List<VideoItem>> _fetchPage(SiteDef site, String query, int page) {
    if (site.id == 'pornhub') {
      return context.read<PhubApi>().search(query, page: page);
    }
    if (site.id == 'xvideos') {
      return context.read<XvideosApi>().search(query, page: page);
    }
    if (site.id == 'mitao') {
      return context.read<MitaoApi>().search(query, page: page);
    }
    if (site.id == 'huangguo') {
      return context.read<HuangGuoApi>().search(query, page: page);
    }
    if (site.isLangmeiParser) {
      return context.read<LangmeiApi>().search(site, query, page: page);
    }
    return context.read<GenericSiteApi>().search(site, query, page: page);
  }

  Future<void> _searchOne(
    SiteDef site,
    String query,
    int page, {
    required bool replace,
    required int gen,
  }) async {
    final id = site.id;
    if (!mounted || gen != _searchGen) return;
    setState(() {
      _loading[id] = true;
      _error[id] = null;
    });
    try {
      final list = await _fetchPage(site, query, page);
      if (!mounted || gen != _searchGen) return;
      final prev = _results[id] ?? [];
      final seen = <String>{
        for (final e in (replace ? <VideoItem>[] : prev)) e.viewkey,
      };
      final fresh = <VideoItem>[];
      for (final e in list) {
        if (seen.add(e.viewkey)) fresh.add(e);
      }
      var merged = replace ? fresh : [...prev, ...fresh];
      // Cap by dropping the newest overflow — never from the front: shifting
      // indices under a scrolled user breaks the feed's onLoadMore delta
      // contract (sublist(before)) and can scroll items out from under them.
      final capped = merged.length > _maxResultsPerSrc;
      if (capped) {
        merged = merged.sublist(0, _maxResultsPerSrc);
      }
      setState(() {
        _results[id] = merged;
        _page[id] = page;
        _loading[id] = false;
        // fresh 为空只说明本页全是已见过的重复项(站点翻页常有漂移),
        // 页码已推进,不能据此关死翻页;末页自然以空列表收尾。
        _hasMore[id] = list.isNotEmpty && merged.length < _maxResultsPerSrc;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _loading[id] = false;
        _error[id] = PlaybackHelpers.friendlyError(e);
      });
    }
  }

  Future<void> _loadMore(SiteDef site) async {
    final id = site.id;
    if (_loading[id] == true || _lastQuery.isEmpty) return;
    if (_hasMore[id] == false) return;
    final next = (_page[id] ?? 1) + 1;
    final q = _queryBySite[id];
    if (q == null) return;
    await _searchOne(site, q, next, replace: false, gen: _searchGen);
  }

  // 双击防抖：同一结果列表被压栈两次会让第一次返回"看起来没反应"。
  bool _navLock = false;

  Future<void> _openFeed(SiteDef site, int index) async {
    if (_navLock) return;
    final items = _results[site.id] ?? [];
    if (items.isEmpty) return;
    final source = site.isLangmeiParser
        ? SearchSource.langmei
        : switch (site.id) {
            'xvideos' => SearchSource.x,
            'mitao' => SearchSource.zhong,
            'pornhub' => SearchSource.ph,
            'huangguo' => SearchSource.huangguo,
            _ => SearchSource.generic,
          };
    _navLock = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SearchFeedScreen(
            items: List<VideoItem>.from(items),
            source: source,
            initialIndex: index,
            title: site.name,
            // Generic sites need the real SiteDef so detail resolution keeps the
            // site-specific parser branches AND mirror failover (instead of
            // degrading to a synthetic custom-site detail query). Langmei 系
            // 详情解析同样需要站点配置（域名/AES 密钥）。
            site:
                source == SearchSource.generic || source == SearchSource.langmei
                ? site
                : null,
            onLoadMore: () async {
              final before = (_results[site.id] ?? []).length;
              await _loadMore(site);
              final all = _results[site.id] ?? [];
              if (all.length <= before) return const <VideoItem>[];
              return all.sublist(before);
            },
          ),
        ),
      );
    } finally {
      _navLock = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final sites = context
        .watch<LayoutSettings>()
        .enabledVideoSites
        .where((s) => s.ready && s.searchable)
        .toList(growable: false);
    final activeId = _effectiveActiveId(sites);
    SiteDef? activeSite;
    for (final s in sites) {
      if (s.id == activeId) {
        activeSite = s;
        break;
      }
    }
    activeSite ??= sites.isEmpty ? null : sites.first;
    final items = activeSite == null
        ? const <VideoItem>[]
        : (_results[activeSite.id] ?? []);
    final loading = activeSite == null
        ? false
        : (_loading[activeSite.id] ?? false);
    final err = activeSite == null ? null : _error[activeSite.id];
    final canPop = Navigator.of(context).canPop();

    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final compactSearch =
        keyboard > 0 && MediaQuery.sizeOf(context).height - keyboard < 180;
    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: compactSearch
          ? null
          : AppBar(automaticallyImplyLeading: canPop, title: const Text('搜索')),
      body: SafeArea(
        top: compactSearch,
        bottom: false,
        child: Column(
          verticalDirection: VerticalDirection.up,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 600;
                  final results = _buildResultsBody(
                    activeSite,
                    items,
                    loading,
                    err,
                  );
                  if (compact) {
                    final height =
                        MediaQuery.textScalerOf(context).scale(12) * 2.6 + 44;
                    if (constraints.maxHeight < height + 1) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      children: [
                        SizedBox(
                          key: const ValueKey('compact_site_selector'),
                          height: height,
                          child: _buildSiteSelector(
                            sites,
                            activeSite,
                            horizontal: true,
                          ),
                        ),
                        const Divider(height: 1),
                        Expanded(child: results),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 108,
                        child: _buildSiteSelector(
                          sites,
                          activeSite,
                          horizontal: false,
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(child: results),
                    ],
                  );
                },
              ),
            ),
            SafeArea(
              top: false,
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                elevation: 0,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _focus,
                          style: const TextStyle(fontSize: 15),
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => _runAll(),
                          decoration: InputDecoration(
                            hintText: '搜索全部已启用网站',

                            filled: true,

                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            prefixIcon: const Icon(Icons.search, size: 20),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.primary,
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onPrimary,
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: _runAll,
                        tooltip: '搜索',
                        icon: const Icon(Icons.search),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSiteSelector(
    List<SiteDef> sites,
    SiteDef? activeSite, {
    required bool horizontal,
  }) {
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ListView.builder(
        scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
        padding: EdgeInsets.symmetric(
          horizontal: horizontal ? 8 : 0,
          vertical: 8,
        ),
        itemCount: sites.length,
        itemBuilder: (_, i) {
          final site = sites[i];
          final selected = site.id == activeSite?.id;
          final count = (_results[site.id] ?? []).length;
          final busy = _loading[site.id] ?? false;
          return SizedBox(
            width: horizontal ? 128 : null,
            child: InkWell(
              borderRadius: horizontal ? BorderRadius.circular(8) : null,
              onTap: () => setState(() => _activeSiteId = site.id),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: horizontal ? 4 : 12,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? Theme.of(
                          context,
                        ).colorScheme.primary.withValues(alpha: .16)
                      : Colors.transparent,
                  borderRadius: horizontal ? BorderRadius.circular(8) : null,
                ),
                child: horizontal
                    ? Row(
                        children: [
                          SiteLogo(site: site, size: 32, local: true),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _buildSiteStatus(
                              site,
                              selected,
                              busy,
                              count,
                            ),
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          SiteLogo(site: site, size: 36, local: true),
                          const SizedBox(height: 6),
                          _buildSiteStatus(site, selected, busy, count),
                        ],
                      ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSiteStatus(SiteDef site, bool selected, bool busy, int count) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          site.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        const SizedBox(height: 2),
        if (busy)
          const SizedBox(
            width: 10,
            height: 10,
            child: CircularProgressIndicator(strokeWidth: 1.5),
          )
        else if (count > 0)
          Text(
            '$count',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 11,
            ),
          )
        else
          const SizedBox(height: 10),
      ],
    );
  }

  Widget _buildResultsBody(
    SiteDef? site,
    List<VideoItem> items,
    bool loading,
    String? err,
  ) {
    if (site == null) {
      return Center(
        child: Text(
          '暂无已启用网站',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (loading && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (err != null && items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                err,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                ),
                onPressed: () {
                  final q = _queryBySite[site.id];
                  if (q == null) {
                    _runAll();
                  } else {
                    _searchOne(site, q, 1, replace: true, gen: _searchGen);
                  }
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (items.isEmpty) {
      return Center(
        child: Text(
          _lastQuery.isEmpty ? '输入关键词，遍历已启用网站' : '${site.name} 暂无结果',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final hasMore = _hasMore[site.id] ?? true;
    final drama = (site.parserId ?? site.id) == 'huangguo';
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels >= n.metrics.maxScrollExtent - 240) {
          if (hasMore && !loading) _loadMore(site);
        }
        return false;
      },
      child: VideoResults(
        key: ValueKey(site.id),
        items: items,
        portrait: drama,
        coverBuilder: drama ? huangGuoCover : null,
        onOpen: (i) => _openFeed(site, i),
        resolveDuration: (site.parserId ?? site.id) == 'fangsung'
            ? (item) =>
                  context.read<GenericSiteApi>().resolveFeedDuration(site, item)
            : null,
        footer: Padding(
          padding: const EdgeInsets.all(12),
          child: Center(
            child: loading
                ? const CircularProgressIndicator.adaptive()
                : hasMore
                ? TextButton(
                    onPressed: () => _loadMore(site),
                    child: const Text('加载更多'),
                  )
                : Text(
                    '没有更多了',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
