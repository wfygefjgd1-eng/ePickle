import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../app_identity.dart';
import '../models/video_item.dart';
import '../services/app_route_observer.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/feed_detail_cache.dart';
import '../services/feed_list_cache.dart';
import '../services/generic_site_api.dart';
import '../services/layout_settings.dart';
import '../services/media_prewarm.dart';
import '../services/mirror_ranker.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/site_tag_feed.dart';
import '../services/source_catalog.dart';
import '../services/xvideos_api.dart';
import '../utils/async_pool.dart';
import '../utils/playback_helpers.dart';
import '../widgets/global_search_field.dart';
import '../widgets/home_platforms.dart';
import '../widgets/player_settings_sheet.dart';
import '../utils/url_text.dart';
import 'huangguo_web_page.dart';
import 'langmei_page.dart';
import 'search_screen.dart';
import 'site_feed_page.dart';

/// Platform browser and multi-site search.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with WidgetsBindingObserver, RouteAware {
  final _searchCtrl = TextEditingController();
  final _focusNode = FocusNode();
  String _versionLabel = '';
  bool _prewarmStarted = false;
  bool _covered = false;
  PageRoute<dynamic>? _route;
  LayoutSettings? _layout;
  bool _lastAggressive = false;
  AppSettings? _settings;
  Timer? _prewarmTimer;

  /// 预热运行代号：开关切换重跑时自增，旧一轮在每个 await 检查点发现代号
  /// 过期即退出——避免"切换开关 → 新旧两轮 _prewarmHomeFeeds 并发"重复
  /// 抓取同一批列表/详情。
  int _prewarmRun = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prewarmStarted = false;
    _settings = context.read<AppSettings>();
    _lastAggressive = _settings!.aggressivePrewarm;
    _settings!.addListener(_onAppSettingsChanged);
    _layout = context.read<LayoutSettings>()..addListener(_onLayoutChanged);
    _loadVersion();
    WidgetsBinding.instance.addPostFrameCallback((_) => _schedulePrewarm());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is! PageRoute || identical(route, _route)) return;
    appRouteObserver.unsubscribe(this);
    _route = route;
    appRouteObserver.subscribe(this, route);
  }

  @override
  void didPushNext() {
    _covered = true;
    _prewarmTimer?.cancel();
  }

  @override
  void didPopNext() {
    _covered = false;
    _schedulePrewarm();
  }

  void _schedulePrewarm() {
    if (!mounted || _covered || _prewarmStarted) return;
    _prewarmTimer?.cancel();
    _prewarmTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) unawaited(_prewarmHomeFeeds());
    });
  }

  void _onLayoutChanged() {
    // A disabled or removed source should no longer consume prefetch slots.
    _prewarmRun++;
    MediaPrewarm.instance.disposeAll('平台列表已变更');
  }

  /// A changed prefetch budget invalidates all work from the previous run.
  void _onAppSettingsChanged() {
    final s = _settings;
    if (!mounted || s == null) return;
    if (s.aggressivePrewarm == _lastAggressive) return;
    _lastAggressive = s.aggressivePrewarm;
    _prewarmRun++;
    if (s.aggressivePrewarm) {
      final layout = context.read<LayoutSettings>();
      for (final site in layout.enabledVideoSites) {
        if (site.directoryTags.isEmpty) continue;
        FeedListCache.clear(
          'directory_${site.id}_${site.directoryTags.first.id}',
        );
      }
      _prewarmStarted = false;
      unawaited(_prewarmHomeFeeds());
    } else {
      MediaPrewarm.instance.setEnabled(false);
    }
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final v = info.version.trim();
      if (!mounted || v.isEmpty) return;
      setState(() => _versionLabel = v);
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    appRouteObserver.unsubscribe(this);
    _prewarmRun++;
    _layout?.removeListener(_onLayoutChanged);
    MediaPrewarm.instance.setEnabled(false);
    _prewarmTimer?.cancel();
    _prewarmTimer = null;
    _prewarmStarted = false;
    _settings?.removeListener(_onAppSettingsChanged);
    _settings = null;
    _searchCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // 快速双击会把同一个路由压栈两次（返回时"看起来没反应"）——按打开期间
  // 加锁的方式防抖：push 的 Future 在出栈时完成，完成后才解锁。
  bool _navLock = false;

  Future<void> _openSite(SiteDef site) async {
    if (_navLock) return;
    _navLock = true;
    try {
      if (site.id == 'huangguo') {
        // 黄果站内入口：网页版卡片网格页（无底部 Tab），点卡片进播放器。
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => HuangGuoWebPage(site: site)));
        return;
      }
      if (site.isLangmeiParser) {
        // 浪妹系站内入口（内置卡片或自添加解析）：动态标签栏 + 搜索 +
        // 网格专用页（隐私会话）。
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => LangmeiPage(site: site)));
        return;
      }
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => SiteFeedPage(site: site)));
    } finally {
      _navLock = false;
    }
  }

  Future<void> _onHomeSearch() async {
    if (_navLock) return;
    _navLock = true;
    _focusNode.unfocus();
    try {
      final q = _searchCtrl.text.trim();
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SearchScreen(
            initialQuery: q.isEmpty ? null : q,
            onQueryChanged: (query) {
              if (!mounted || _searchCtrl.text == query) return;
              _searchCtrl.value = TextEditingValue(
                text: query,
                selection: TextSelection.collapsed(offset: query.length),
              );
            },
          ),
        ),
      );
    } finally {
      _navLock = false;
    }
  }

  void _openSettings() {
    showPlayerSettingsSheet(context);
  }

  Future<void> _removeSite(SiteDef site) async {
    final lay = context.read<LayoutSettings>();
    if (site.custom) {
      await lay.removeCustomUrl(site.primaryHost);
      return;
    }
    final removed = await lay.toggleVideoSite(site.id, false);
    if (!removed && mounted) {
      PlaybackHelpers.toast(context, '至少保留一个视频站点');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedulePrewarm();
    } else {
      _prewarmTimer?.cancel();
      _prewarmRun++;
    }
  }

  Future<void> _prewarmHomeFeeds() async {
    if (_prewarmStarted || !mounted || _covered || _navLock) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    _prewarmStarted = true;
    final runId = ++_prewarmRun;
    final settings = _settings!;
    final aggressive = settings.aggressivePrewarm;
    MediaPrewarm.instance.setEnabled(aggressive);
    bool current() => mounted && runId == _prewarmRun;
    bool idle() => current() && !_covered && !_navLock;

    // Prioritize visible cards. A slow mirror must not hold up the whole
    // queue, and a page opened during warmup can reuse its pending response.
    final sites = _layout!.enabledVideoSites
        .where(
          (s) =>
              s.ready &&
              s.directoryTags.isNotEmpty &&
              s.id != 'huangguo' &&
              !s.isLangmeiParser,
        )
        .toList(growable: false);

    Future<void> warmDetails(
      int rank,
      SiteDef site,
      List<VideoItem> list,
    ) async {
      // Only the first few visible rows merit speculative detail requests.
      final count = aggressive ? 4 : 1;
      for (var i = 0; i < list.length && i < count && idle(); i++) {
        final item = list[i];
        final detail = await FeedDetailCache.stage(
          item.url,
          () => _prewarmDetail(site, item),
          isCurrent: current,
        );
        if (!idle()) return;
        if (aggressive &&
            i == 0 &&
            detail != null &&
            rank < MediaPrewarm.maxWarmPlayers) {
          unawaited(
            MediaPrewarm.instance.warm(
              site: site,
              item: item,
              detail: detail,
              qualityCap: settings.qualityCap,
            ),
          );
        }
      }
    }

    final details = <Future<void>>[];
    await runBounded(
      sites.indexed,
      concurrency: 4,
      isCurrent: idle,
      run: (entry) async {
        final (rank, site) = entry;
        final tag = site.directoryTags.first;
        final key = 'directory_${site.id}_${tag.id}';
        if (FeedListCache.take(key) != null) return;
        try {
          final list = await FeedListCache.stageFirstPage(
            key,
            () => _fetchPrewarmList(site, tag),
            isCurrent: current,
          );
          if (idle() && rank < 4 && list.isNotEmpty) {
            details.add(warmDetails(rank, site, list));
          }
        } catch (_) {
          // The foreground loader retries using its full mirror budget.
        }
      },
    );
    await Future.wait(details);
  }

  /// Prefetch one item's detail into [FeedDetailCache]; returns the fetched
  /// detail (null on skip/failure) so the aggressive path can chain the
  /// decoder prewarm onto it.
  ///
  /// Routing MUST mirror the player screens' `_fetchDetail` (URL-based
  /// overrides first, then the site's own parser): caching a detail parsed
  /// with the wrong site's rules would poison the feed's playback.
  Future<VideoDetail?> _prewarmDetail(SiteDef site, VideoItem item) async {
    final host = Uri.tryParse(item.url)?.host ?? '';
    bool matchesHost(String domain) =>
        host == domain || host.endsWith('.$domain');
    try {
      final Future<VideoDetail> fetch;
      if (host.contains('huangguoai') || matchesHost('gitiecgad.cc')) {
        // 黄果 detail/episode flow lives in HuangGuoWebPage — skip.
        return null;
      } else if (matchesHost('xvideos.com') || matchesHost('xvideos.es')) {
        fetch = context.read<XvideosApi>().getVideoDetail(item.url);
      } else if (matchesHost('mitaohk.com')) {
        fetch = context.read<MitaoApi>().getVideoDetail(item.url);
      } else if (matchesHost('pornhub.com') || matchesHost('pornhub.org')) {
        fetch = context.read<PhubApi>().getVideoDetail(item.url);
      } else if (site.id == 'pornhub' ||
          site.id == 'xvideos' ||
          site.id == 'mitao') {
        // Built-in card item that stayed on its own host family.
        fetch = switch (site.id) {
          'pornhub' => context.read<PhubApi>().getVideoDetail(item.url),
          'xvideos' => context.read<XvideosApi>().getVideoDetail(item.url),
          _ => context.read<MitaoApi>().getVideoDetail(item.url),
        };
      } else {
        // Generic sites: the screens parse a URL that points at another
        // catalog site with THAT site's rules — never prewarm those, the
        // cached detail could carry the wrong parser's streams.
        final hostSite = SourceCatalog.videoSiteForHost(host);
        if (hostSite != null && hostSite.id != site.id) return null;
        fetch = context.read<GenericSiteApi>().getVideoDetail(site, item.url);
      }
      final detail = await fetch;
      // 被墙/不可播的详情不进缓存，也不返回——调用方的激进预热链会拿返回值
      // 去预初始化解码器，喂一个不可播详情只会白占一个解码器槽位。
      if (detail.countryBlocked || detail.unavailable) return null;
      // 浏览器兜底详情（无原生流、只能开 WebView）同样不进缓存：首页预取
      // 发生在用户点卡片之前，一次瞬时抽取失败会被当成"只能网页播"缓存，
      // 播放页于是直接开 WebView；退出重进清缓存后才恢复原生播放——正是
      // 用户反馈的"突然全变网页、重进才好"。播放页会自己重试抽取。
      if (detail.prefersBrowserPlayer || detail.streams.isEmpty) return null;
      return detail;
    } catch (_) {
      return null;
    }
  }

  Future<List<VideoItem>> _fetchPrewarmList(
    SiteDef site,
    SiteTag tag, {
    int page = 1,
  }) {
    switch (site.id) {
      case 'pornhub':
        if (tag.id == 'asian') {
          return context.read<PhubApi>().fetchAsian(limit: 40, maxUrls: 2);
        }
        return context.read<PhubApi>().fetchRecommend(limit: 40, maxUrls: 2);
      case 'xvideos':
        return context.read<XvideosApi>().fetchFeed(limit: 40, maxUrls: 2);
      case 'mitao':
        return context.read<MitaoApi>().fetchZhong(limit: 40, maxPages: 2);
      case 'huangguo':
        // 黄果 opens HuangGuoWebPage, which does not consume
        // FeedListCache — skip prewarm so we never spend network on a cache
        // nobody reads.
        return Future.value(const <VideoItem>[]);
      default:
        return context.read<GenericSiteApi>().fetchFeed(
          site,
          tagId: tag.id,
          page: page,
          limit: SiteTagFeed.pageLimit(site),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = context.watch<LayoutSettings>();
    final appearance = context.select<AppSettings, Appearance>(
      (s) => s.appearance,
    );
    final original = appearance.home == HomeLayout.original;
    final colors = Theme.of(context).colorScheme;
    final grouped = appearance.home == HomeLayout.grouped;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final compactSearch =
        keyboard > 0 && MediaQuery.sizeOf(context).height - keyboard < 180;
    return Scaffold(
      appBar: compactSearch
          ? null
          : AppBar(
              centerTitle: original,
              toolbarHeight: original ? 56 : 64,
              titleSpacing: original ? null : 18,
              title: original
                  ? Text(
                      _versionLabel.isEmpty
                          ? appDisplayName
                          : '$appDisplayName $_versionLabel',
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        const Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              appDisplayName,
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -1.1,
                              ),
                            ),
                          ),
                        ),
                        if (_versionLabel.isNotEmpty) ...[
                          const SizedBox(width: 9),
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Text(
                              'v$_versionLabel',
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
              actions: [
                ValueListenableBuilder<bool>(
                  valueListenable: MirrorRanker.instance.probing,
                  builder: (_, probing, _) => !probing
                      ? const SizedBox.shrink()
                      : const Tooltip(
                          message: '正在检测平台连接',
                          child: Padding(
                            padding: EdgeInsets.all(8),
                            child: SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                              ),
                            ),
                          ),
                        ),
                ),
                if (!original)
                  _HeaderButton(
                    tooltip: grouped ? '切换双列卡片' : '切换分组列表',
                    icon: grouped
                        ? Icons.grid_view_rounded
                        : Icons.view_list_rounded,
                    onTap: () => context.read<AppSettings>().setAppearance(
                      appearance.copyWith(
                        home: grouped ? HomeLayout.grid : HomeLayout.grouped,
                      ),
                    ),
                  ),
                _HeaderButton(
                  tooltip: '设置',
                  icon: Icons.settings_outlined,
                  onTap: _openSettings,
                ),
                const SizedBox(width: 10),
              ],
            ),
      body: SafeArea(
        top: compactSearch,
        bottom: false,
        child: Column(
          children: [
            if (appearance.search == SearchLayout.unified)
              Padding(
                key: const ValueKey('home_search_bar'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: GlobalSearchField(
                  controller: _searchCtrl,
                  focusNode: _focusNode,
                  onSearch: _onHomeSearch,
                ),
              )
            else
              _OriginalHomeSearchBar(
                controller: _searchCtrl,
                focusNode: _focusNode,
                original: original,
                onSearch: _onHomeSearch,
              ),
            Expanded(
              child: ValueListenableBuilder<bool>(
                valueListenable: MirrorRanker.instance.probing,
                builder: (ctx, _, _) => HomePlatforms(
                  sites: layout.enabledVideoSites,
                  liveSites: layout.enabledLiveSites,
                  defaultLiveId: layout.liveSite?.id,
                  appearance: appearance,
                  onTap: _openSite,
                  onRemove: _removeSite,
                  onChangeMirror: _showMirrorOverrideDialog,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 长按卡片手动更换站点域名（设置开关开启时才可用）。
  /// 保存后走 MirrorRanker 持久化存储，重启仍生效；立即用于后续抓取。
  Future<void> _showMirrorOverrideDialog(SiteDef site) async {
    if (!mounted) return;
    final settings = context.read<AppSettings>();
    if (!settings.manualMirrorEnabled) return;
    final ranker = MirrorRanker.instance;
    final current = ranker.manualBase(site.id);
    final ctrl = TextEditingController(text: current ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: Theme.of(context).cardColor,
        title: Text('更换 ${site.name} 域名'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              current == null
                  ? '输入一个新的域名（如 https://新域名.com），保存后立即生效并跨重启保留。'
                  : '当前手动域名：$current',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              style: const TextStyle(fontSize: 15),
              decoration: const InputDecoration(
                hintText: 'https://example.com',

                filled: true,

                isDense: true,
                border: OutlineInputBorder(borderSide: BorderSide.none),
              ),
            ),
          ],
        ),
        actions: [
          if (current != null)
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('清除'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, null),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    // 对话框已关闭，取完输入值延迟释放控制器：pop 即完成 Future，但退场
    // 动画期间 TextField 仍挂在树上并持有它，立即 dispose 会踩
    // notifyListeners-after-dispose 断言（该对话框可反复打开）。
    final entered = ctrl.text.trim();
    Future.delayed(const Duration(milliseconds: 350), ctrl.dispose);
    if (saved == null) return;
    if (!saved) {
      await ranker.clearManualBasePersisted(site.id);
      if (mounted) setState(() {});
      return;
    }
    // 规范化：补 scheme、去结尾斜杠，必须能解析出 host。
    var value = entered;
    if (value.isEmpty) return;
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'https://$value';
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('域名格式不对，请检查后重试'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }
    final normalized = value.withoutTrailingSlash;
    await ranker.setManualBasePersisted(site.id, normalized);
    if (mounted) setState(() {});
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: CircleAvatar(
      radius: 19,
      backgroundColor: Theme.of(context).cardColor,
      child: Icon(
        icon,
        size: 22,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );
}

class _OriginalHomeSearchBar extends StatelessWidget {
  const _OriginalHomeSearchBar({
    required this.controller,
    required this.focusNode,
    required this.original,
    required this.onSearch,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool original;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('home_search_bar'),
      padding: EdgeInsets.fromLTRB(
        original ? 12 : 16,
        4,
        original ? 12 : 16,
        6,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              style: const TextStyle(fontSize: 16),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => onSearch(),
              onTapOutside: (_) => focusNode.unfocus(),
              decoration: InputDecoration(
                hintText: '搜索全部已启用网站',
                fillColor: original
                    ? colors.surface
                    : colors.surfaceContainerHigh,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(original ? 24 : 15),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: colors.onSurfaceVariant,
                  size: 23,
                ),
                suffixIcon: original
                    ? null
                    : ValueListenableBuilder<TextEditingValue>(
                        valueListenable: controller,
                        builder: (_, edit, _) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (edit.text.isNotEmpty)
                              IconButton(
                                tooltip: '清空搜索',
                                icon: const Icon(Icons.cancel, size: 18),
                                onPressed: controller.clear,
                              ),
                            IconButton(
                              tooltip: '搜索',
                              onPressed: onSearch,
                              icon: Icon(
                                Icons.arrow_circle_right_rounded,
                                size: 27,
                                color: colors.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
          if (original) ...[
            const SizedBox(width: 8),
            FilledButton(onPressed: onSearch, child: const Text('搜')),
          ],
        ],
      ),
    );
  }
}
