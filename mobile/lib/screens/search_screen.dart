import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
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
import '../utils/request_scope.dart';
import '../widgets/global_search_field.dart';
import '../widgets/huangguo_cover.dart';
import '../widgets/search_platform_bar.dart';
import '../widgets/site_logo.dart';
import '../widgets/video_card.dart';
import 'search_feed_screen.dart';
import 'video_feed_screen.dart';

/// Both search layouts share a single query, paging and playback session.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.initialQuery, this.onQueryChanged});

  final String? initialQuery;
  final ValueChanged<String>? onQueryChanged;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  String _lastQuery = '';
  final _queryBySite = <String, String>{};
  int _searchGen = 0;
  static const _maxSearchConcurrency = 6;
  final _queued = <SiteDef>[];
  final _nextPages = <String, Future<void>>{};
  var _requests = RequestScope();
  int _running = 0;
  bool _paused = false;
  String? _activeSiteId;
  PageStorageBucket _positions = PageStorageBucket();

  final Map<String, List<VideoItem>> _results = {};
  final Map<String, bool> _loading = {};
  final Map<String, String?> _error = {};
  final Map<String, int> _page = {};
  final Map<String, bool> _hasMore = {};

  static const _maxResultsPerSrc = 200;

  List<SiteDef> _sites(LayoutSettings layout) => layout.visibleSites
      .where((s) => s.ready && s.searchable)
      .toList(growable: false);

  void _selectPlatform(String? id) {
    _unfocus();
    if (id != _activeSiteId) setState(() => _activeSiteId = id);
  }

  void _resetResults() {
    _requests.cancel('query changed');
    _requests = RequestScope();
    _queued.clear();
    _nextPages.clear();
    _running = 0;
    _positions = PageStorageBucket();
    _queryBySite.clear();
    _results.clear();
    _error.clear();
    _loading.clear();
    _page.clear();
    _hasMore.clear();
  }

  void _clearSearch() {
    if (_lastQuery.isEmpty) return;
    setState(() {
      ++_searchGen;
      _lastQuery = '';
      _activeSiteId = null;
      _resetResults();
    });
    widget.onQueryChanged?.call('');
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    WidgetsBinding.instance.removeObserver(this);
    ++_searchGen;
    _queued.clear();
    _requests.cancel('search closed');
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _paused = state != AppLifecycleState.resumed;
    if (!_paused) _drainQueries(_searchGen);
  }

  // Release a slot as soon as any provider finishes. When the user selects
  // a platform it should be next in line, even in a large custom catalog.
  void _drainQueries(int gen) {
    if (!mounted || _paused || gen != _searchGen) return;
    while (_running < _maxSearchConcurrency && _queued.isNotEmpty) {
      final priority = _queued.indexWhere((s) => s.id == _activeSiteId);
      final site = _queued.removeAt(priority < 0 ? 0 : priority);
      final query = _queryBySite[site.id]!;
      _running++;
      unawaited(
        _searchOne(site, query, 1, replace: true, gen: gen).whenComplete(() {
          if (!mounted || gen != _searchGen) return;
          _running--;
          _drainQueries(gen);
        }),
      );
    }
  }

  void _unfocus() {
    _focus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  Future<void> _runAll() async {
    final q = _controller.text.trim();
    if (q.isEmpty) {
      _clearSearch();
      _focus.requestFocus();
      return;
    }
    _unfocus();
    if (q == _lastQuery && _loading.values.any((busy) => busy)) return;
    final sites = _sites(context.read<LayoutSettings>());
    final gen = ++_searchGen;

    setState(() {
      _lastQuery = q;
      _resetResults();
      for (final s in sites) {
        _loading[s.id] = true;
      }
    });
    widget.onQueryChanged?.call(q);
    if (sites.isEmpty) return;

    final tr = context.read<Translator>();
    final needsTranslation = tr.containsChinese(q);
    final waiting = <SiteDef>[];
    void start(SiteDef site, String query) {
      _queryBySite[site.id] = query;
      _queued.add(site);
    }

    // Match the search form's language. Keep the original text for
    // Chinese-language providers, including their custom mirrors.
    const chinese = {
      'mitao',
      'huangguo',
      'langmei',
      'yaofafa',
      'md91',
      'qinav',
      'papalah',
      'fangsung',
      'generic_vod',
    };
    // 85RO serves an English index with our browser locale. Its index uses
    // category adjectives (e.g. “Japanese”) rather than country names.
    const categoryTerms = {
      '日本': 'japanese',
      '中国': 'chinese',
      '中國': 'chinese',
      '韩国': 'korean',
      '韓國': 'korean',
    };
    for (final site in sites) {
      final parser = site.parserId ?? site.id;
      final categoryTerm = categoryTerms[q];
      if (parser == 'ro85' && categoryTerm != null) {
        start(site, categoryTerm);
        continue;
      }
      if (!needsTranslation || chinese.contains(parser)) {
        start(site, q);
        continue;
      }
      // Live directory labels are more specific than machine translation
      // for tags (e.g. 亚洲 → asian). Handles are supplied verbatim.
      final tag = site.kind == SiteKind.live
          ? site.directoryTags.where((t) => t.label == q).firstOrNull
          : null;
      if (tag != null) {
        start(site, tag.id);
      } else {
        waiting.add(site);
      }
    }
    _drainQueries(gen);
    if (waiting.isEmpty) return;
    var translated = q;
    try {
      final result = (await tr.zhToEn(q).timeout(const Duration(seconds: 4)))
          .trim();
      if (result.isNotEmpty) translated = result;
    } catch (_) {}
    if (!mounted || gen != _searchGen) return;
    for (final site in waiting) {
      start(site, translated);
    }
    _drainQueries(gen);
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
    if (_loading[id] != true) {
      setState(() {
        _loading[id] = true;
        _error[id] = null;
      });
    }
    try {
      final list = await _requests.run(() => _fetchPage(site, query, page));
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
        // Stripchat only exposes a single search snapshot. Stop when
        // a provider ignores pagination instead of requesting it forever.
        _hasMore[id] =
            !site.isStripchat &&
            fresh.isNotEmpty &&
            merged.length < _maxResultsPerSrc;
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
    final pending = _nextPages[id];
    if (pending != null) return pending;
    if (_loading[id] == true || _lastQuery.isEmpty) return;
    if (_hasMore[id] == false) return;
    final next = (_page[id] ?? 1) + 1;
    final q = _queryBySite[id];
    if (q == null) return;
    final request = _searchOne(site, q, next, replace: false, gen: _searchGen);
    _nextPages[id] = request;
    try {
      await request;
    } finally {
      if (identical(_nextPages[id], request)) _nextPages.remove(id);
    }
  }

  void _retry(SiteDef site) {
    final q = _queryBySite[site.id];
    if (q == null || _loading[site.id] == true) return;
    if (_results[site.id]?.isNotEmpty == true) {
      _loadMore(site);
    } else {
      _searchOne(site, q, 1, replace: true, gen: _searchGen);
    }
  }

  // 双击防抖：同一结果列表被压栈两次会让第一次返回"看起来没反应"。
  bool _navLock = false;

  Future<void> _openFeed(SiteDef site, int index) async {
    if (_navLock) return;
    final items = _results[site.id] ?? [];
    if (index < 0 || index >= items.length) return;
    final source = SearchSource.forSite(site);
    final gen = _searchGen;
    var delivered = items.length;
    _navLock = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => site.kind == SiteKind.live
              ? VideoFeedScreen(
                  site: site,
                  initialItems: List.of(items),
                  initialIndex: index,
                  initialItemsOnly: true,
                  autoStart: true,
                )
              : SearchFeedScreen(
                  items: List<VideoItem>.from(items),
                  source: source,
                  initialIndex: index,
                  title: site.name,
                  // Keep the exact provider for history, likes and custom parsers.
                  site: site,
                  onLoadMore: () async {
                    if (!mounted || gen != _searchGen) return [];
                    // The grid may already be paging while the player opens.
                    // Deliver everything since its own snapshot exactly once.
                    if ((_results[site.id]?.length ?? 0) <= delivered) {
                      await _loadMore(site);
                    }
                    if (!mounted || gen != _searchGen) return [];
                    final all = _results[site.id] ?? [];
                    if (all.length <= delivered) return [];
                    final extra = all.sublist(delivered);
                    delivered = all.length;
                    return extra;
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
    final sites = _sites(context.watch<LayoutSettings>());
    final selected = sites.where((s) => s.id == _activeSiteId).firstOrNull;
    final layout = context.select<AppSettings?, SearchLayout>(
      (s) => s?.appearance.search ?? SearchLayout.original,
    );
    if (layout == SearchLayout.original) {
      return _original(sites, selected ?? sites.firstOrNull);
    }
    final single = sites.length == 1 ? sites.first : selected;
    final canPop = Navigator.of(context).canPop();
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: canPop ? BackButton(color: colors.primary) : null,
        leadingWidth: 48,
        toolbarHeight: 64,
        titleSpacing: 0,
        title: Padding(
          padding: EdgeInsets.only(left: canPop ? 0 : 16, right: 16),
          child: GlobalSearchField(
            controller: _controller,
            focusNode: _focus,
            autofocus: widget.initialQuery?.trim().isNotEmpty != true,
            onSearch: _runAll,
            onClear: _clearSearch,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, size) {
            if (size.maxHeight < 52) return const SizedBox.shrink();
            if (sites.isEmpty) {
              return _message(
                Icons.public_off_outlined,
                '暂无可搜索的平台',
                '可以在设置的“管理平台”中开启平台',
              );
            }
            if (_lastQuery.isEmpty) {
              return _message(
                Icons.search_rounded,
                '搜索视频',
                '输入关键词，同时搜索 ${sites.length} 个平台',
              );
            }
            final platforms = [
              for (final s in sites)
                (
                  site: s,
                  count: _results[s.id]?.length ?? 0,
                  busy: _loading[s.id] == true,
                  failed: _error[s.id] != null,
                ),
            ];
            final pending = platforms.any((p) => p.busy);
            return Column(
              children: [
                if (sites.length > 1 && size.maxHeight >= 120)
                  SearchPlatformBar(
                    platforms: platforms,
                    selected: single?.id,
                    onSelect: _selectPlatform,
                  ),
                SizedBox(
                  height: 6,
                  child: pending && single == null
                      ? const Align(
                          alignment: Alignment.bottomCenter,
                          child: LinearProgressIndicator(minHeight: 2),
                        )
                      : null,
                ),
                Expanded(
                  child: PageStorage(
                    key: ValueKey(_searchGen),
                    bucket: _positions,
                    child: single == null
                        ? _overview(sites, pending)
                        : _buildResultsBody(single),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _message(
    IconData icon,
    String title,
    String detail, {
    Widget? action,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: colors.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              detail,
              style: TextStyle(fontSize: 15, color: colors.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[const SizedBox(height: 10), action],
          ],
        ),
      ),
    );
  }

  Widget _overview(List<SiteDef> sites, bool pending) {
    // Insert each platform when it returns. A slow response cannot push the
    // currently visible groups down while the user is scrolling.
    final available = {for (final site in sites) site.id: site};
    final hits = [
      for (final entry in _results.entries)
        if (entry.value.isNotEmpty && available.containsKey(entry.key))
          available[entry.key]!,
    ];
    final failed = sites
        .where(
          (s) => _error[s.id] != null && _results[s.id]?.isNotEmpty != true,
        )
        .toList();
    final retry = failed.isEmpty
        ? null
        : TextButton.icon(
            icon: const Icon(Icons.refresh_rounded, size: 20),
            label: Text('重试失败的平台（${failed.length}）'),
            onPressed: () => failed.forEach(_retry),
          );
    if (hits.isEmpty) {
      if (pending) {
        return _message(
          Icons.manage_search_rounded,
          '正在搜索',
          '正在查询 ${sites.length} 个平台',
        );
      }
      final allFailed = failed.length == sites.length;
      return _message(
        allFailed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
        allFailed ? '暂时无法获取结果' : '没有找到相关视频',
        allFailed ? '请检查网络后重试' : '换个关键词试试',
        action: retry,
      );
    }
    return ListView.builder(
      key: const PageStorageKey('search_overview'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewPaddingOf(context).bottom + 16,
      ),
      itemCount: hits.length + (retry == null ? 0 : 1),
      itemBuilder: (context, i) {
        if (i == hits.length) return Center(child: retry);
        final site = hits[i];
        final items = _results[site.id]!;
        return Column(
          key: ValueKey('search_section_${site.id}'),
          children: [
            SearchGroupHeading(
              site: site,
              count: items.length,
              onTap: () => _selectPlatform(site.id),
            ),
            _videos(site, items, preview: true),
          ],
        );
      },
    );
  }

  Widget _original(List<SiteDef> sites, SiteDef? activeSite) {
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
                  final results = PageStorage(
                    key: ValueKey(_searchGen),
                    bucket: _positions,
                    child: _buildResultsBody(activeSite),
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
              onTap: () => _selectPlatform(site.id),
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

  Widget _buildResultsBody(SiteDef? site) {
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
    final items = _results[site.id] ?? const <VideoItem>[];
    final loading = _loading[site.id] ?? false;
    final err = _error[site.id];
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
                onPressed: () => _retry(site),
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
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.depth == 0 &&
            n.metrics.extentAfter <= 240 &&
            hasMore &&
            !loading &&
            err == null) {
          _loadMore(site);
        }
        return false;
      },
      child: _videos(
        site,
        items,
        footer: Padding(
          padding: const EdgeInsets.all(12),
          child: Center(
            child: loading
                ? const CircularProgressIndicator.adaptive()
                : err != null
                ? TextButton.icon(
                    onPressed: () => _retry(site),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试加载'),
                  )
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

  Widget _videos(
    SiteDef site,
    List<VideoItem> items, {
    bool preview = false,
    Widget footer = const SizedBox.shrink(),
  }) {
    final parser = site.parserId ?? site.id;
    final drama = parser == 'huangguo';
    return VideoResults(
      key: PageStorageKey(
        preview ? 'search_carousel_${site.id}' : 'search_videos_${site.id}',
      ),
      items: items,
      preview: preview,
      portrait: drama,
      live: site.kind == SiteKind.live,
      coverBuilder: drama ? huangGuoCover : null,
      onOpen: (i) => _openFeed(site, i),
      resolveDuration: GenericSiteApi.supportsFeedDuration(site)
          ? (item) => _requests.run(
              () => context.read<GenericSiteApi>().resolveFeedDuration(
                site,
                item,
              ),
            )
          : null,
      footer: footer,
      bottomPadding: MediaQuery.viewPaddingOf(context).bottom + 12,
    );
  }
}
