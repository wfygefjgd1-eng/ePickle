import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/feed_kind.dart';
import '../models/video_item.dart';
import '../services/generic_site_api.dart';
import '../services/huangguo_api.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/translator.dart';
import '../services/xvideos_api.dart';
import '../services/app_settings.dart';
import '../services/app_route_observer.dart';
import '../services/auto_rotate_controller.dart';
import '../services/cache_manager.dart';
import '../services/feed_detail_cache.dart';
import '../services/feed_list_cache.dart';
import '../services/mirror_ranker.dart';
import '../services/media_prewarm.dart';
import '../services/player_chrome.dart';
import '../services/source_catalog.dart';
import '../services/watch_history.dart';
import '../utils/http_headers.dart';
import '../utils/playback_helpers.dart';
import '../widgets/player_settings_sheet.dart';
import '../widgets/stripchat_live_view.dart';
import '../widgets/video_player_page.dart';

export '../models/feed_kind.dart';

/// Vertical feed: one active player plus a small foreground-only preload pool.
class VideoFeedScreen extends StatefulWidget {
  const VideoFeedScreen({
    super.key,
    this.kind = VideoFeedKind.hot,
    this.autoStart = false,
    this.site,
    this.tagId,
    this.initialItems = const [],
    this.initialIndex = 0,
    this.initialItemsOnly = false,
  });

  final VideoFeedKind kind;
  final bool autoStart;

  /// When set, non-native sites use [GenericSiteApi].
  final SiteDef? site;
  final String? tagId;
  final List<VideoItem> initialItems;
  final int initialIndex;

  /// A saved room or search snapshot must not append the popular feed.
  final bool initialItemsOnly;

  @override
  State<VideoFeedScreen> createState() => VideoFeedScreenState();
}

class VideoFeedScreenState extends State<VideoFeedScreen>
    with WidgetsBindingObserver, RouteAware {
  late final WatchSession _watchSession;
  String get _siteId =>
      widget.site?.id ??
      switch (widget.kind) {
        VideoFeedKind.x => 'xvideos',
        VideoFeedKind.zhong => 'mitao',
        _ => 'pornhub',
      };
  final List<VideoItem> _items = [];
  final Set<String> _seen = {};
  late final PageController _pageCtrl;

  /// Only the currently playing controller (never multiple).
  VideoPlayerController? _controller;
  VideoPlayerController? _frozenController;
  int? _frozenIndex;
  int _frozenStreamHeight = 0;
  String? _browserLiveUrl;
  bool _browserIsStripchat = false;
  bool _livePaused = false;

  /// 直播自动切换防抖：动画进行中忽略并发到达的失败/超时信号。
  bool _autoAdvancingLive = false;
  int _currentIndex = 0;
  int _loadSeq = 0;

  /// 列表窗口结构版本：仅在 [_trimItemsWindow] 重基索引时递增。
  /// 700ms 延迟任务（自动跳过）捕获旧值，回调时若已重基则作废——旧
  /// fromIndex/next 指向重基后完全不同的条目，强行播放会张冠李戴。
  int _itemsEpoch = 0;

  /// Pre-buffered next video controllers (paused, muted) for instant swipe.
  final List<PreloadSlot> _preloadSlots = [];

  /// Consecutive failed plays (no signal / blocked / unavailable) before
  /// auto-skip gives up — prevents an infinite skip loop on a dead feed.
  int _consecutiveFailures = 0;

  bool _loading = false;
  bool _loadingMore = false;
  int _genericPage = 1;
  bool _pageLoading = false;
  bool _muted = false;
  bool _active = false;
  bool _appInForeground = true;
  bool _allowPop = false;
  bool _exiting = false;
  bool _resumePlaybackOnRouteReturn = false;
  bool _resumePlaybackOnForeground = false;
  int _lifecycleEpoch = 0;
  String? _error;
  String _titleText = '';

  /// Set while [MirrorRanker.instance.probing] is true; when the probe run
  /// concludes and the feed is still stuck on a load error, one retry of the
  /// feed load is fired (see [_onMirrorProbeChanged]).
  bool _probeRetryArmed = false;
  final ValueNotifier<String> _speedLabel = ValueNotifier<String>('');

  Timer? _progressTimer;
  Timer? _retryTimer;
  Timer? _loadMoreTimer;
  Timer? _liveWatchdog;
  // 冷启动空批次连续重试计数：站点持续返回可解析但为空的列表（如 Cloudflare
  // 拦截页被当成 200 空页）时，1 秒重试必须有上限，否则每秒 7+ 个上游请求
  // 打到源站直到离开本页。
  int _emptyColdRetries = 0;
  final ValueNotifier<double> _sliderValue = ValueNotifier(0);
  final ValueNotifier<String> _currentTime = ValueNotifier('0:00');
  final ValueNotifier<String> _totalTime = ValueNotifier<String>('0:00');
  int _baseSpeed = 1500;
  double _lastBufferedMs = 0;
  int _lastTickMs = 0;
  double _lastPosMs = 0;
  String _lastSpeedLabel = '';
  double _smoothedSpeedKbps = 0;
  int _speedSamples = 0;
  final Map<int, VideoDetail> _detailCache = {};

  /// 已对哪些条目做过"浏览器兜底详情→原生流"的一次性重试，避免每次播放
  /// 都为一个真的只能网页播的条目重复等待。
  final Set<String> _browserOnlyRetried = {};
  int _preloadCycle = 0;
  int _preloadWaveIndex = -1;
  bool _seeking = false;

  /// Last playhead the progress UI could trust. Cleared whenever a fresh
  /// decoder is attached (a brand-new controller honestly starts at 0:00), so
  /// the glitch filter never fights a legitimate restart.
  Duration? _lastGoodPos;

  /// Target of a seek the player has not confirmed yet, plus the epoch (ms)
  /// after which the pin gives up. While pinned the progress bar and the time
  /// label stay on that target: the platform reports an unknown (≈0) position
  /// while it refetches the seeked-to segment, which used to snap the bar back
  /// to the origin — "像重新载入了视频".
  Duration? _seekPin;
  int _seekPinUntilMs = 0;

  /// Consecutive readings the filter rejected while unpinned. Persisting for
  /// [_glitchTicksToTrust] ticks means the player really is where it says (a
  /// genuine restart), so filtering stops and the UI reports the truth.
  int _glitchTicks = 0;

  VideoDetail? _currentDetail;
  PlayerChrome? _chrome;
  AutoRotateController? _autoRotate;
  AppSettings? _settings;
  final Set<VideoPlayerController> _initializingControllers = {};

  int _currentStreamHeight = 0;
  int? _sessionQualityCap;
  int _stallTicks = 0;
  bool _stallLowering = false;
  bool _stallLoweredForItem = false;

  /// 连续掉进 WebView 兜底的条目数（原生播放成功即清零）。≥1 时给下一条
  /// 更大的原生重试预算（22s/3 候选），打破"一条跳网页后条条跳网页"的
  /// 级联（瞬时网络抖动期间 14s/2 候选会条条超时）。
  int _webviewFallbackStreak = 0;

  /// Ignore stall until this ms epoch. Long after resume (iOS progress freeze).
  int _stallArmedAfterMs = 0;

  /// Ignore PageView callbacks while re-syncing after portrait↔landscape layout.
  bool _resyncingPage = false;

  /// MUST include site id — otherwise all sites sharing kind=hot load the same list.
  String get _cacheKey {
    final siteId = widget.site?.id ?? 'legacy';
    final tag = widget.tagId ?? widget.kind.name;
    return '${siteId}_$tag';
  }

  late final Map<String, String> _httpHeaders = _buildHeaders();
  PageRoute<dynamic>? _route;

  int get _effectiveQualityCap {
    if (_sessionQualityCap != null) return _sessionQualityCap!;
    // Prefer cached settings — avoid context.read after dispose / mid-async.
    return _settings?.qualityCap ?? 0;
  }

  /// Keep the decoder budget identical on iOS and Android.
  int get _preloadSlotCount => PlaybackHelpers.preloadSlotCount;

  bool get _canRun => mounted && _active && _appInForeground;

  /// Live list hard cap (window around current index).
  static const _maxLiveItems = 150;

  /// How long a seek target is held in the progress UI before the player's own
  /// (possibly bogus) reading is believed again.
  static const _seekPinWindowMs = 6000;

  /// Rejected readings after which the platform reading wins.
  static const _glitchTicksToTrust = 8;

  /// Initialize or resize preload slots list to match current slot count.
  void _ensurePreloadSlots() {
    final count = _preloadSlotCount;
    if (_preloadSlots.length < count) {
      _preloadSlots.addAll(
        List.generate(count - _preloadSlots.length, (_) => PreloadSlot()),
      );
    } else if (_preloadSlots.length > count) {
      // Dispose excess slots
      for (var i = count; i < _preloadSlots.length; i++) {
        _disposePreloadSlot(_preloadSlots[i]);
      }
      _preloadSlots.removeRange(count, _preloadSlots.length);
    }
  }

  /// Dispose a single preload slot.
  void _disposePreloadSlot(PreloadSlot slot) {
    final p = slot.controller;
    slot.controller = null;
    slot.index = null;
    slot.stream = null;
    slot.retries = 0;
    if (p != null) {
      // ignore: unawaited_futures
      p.pause().catchError((_) {}).whenComplete(() {
        try {
          p.dispose();
        } catch (_) {}
      });
    }
  }

  /// Swap the buffered content of [src] into slot 0 so an already-buffered
  /// next video survives the slot reshuffle without re-initializing.
  void _promoteSlot(PreloadSlot src) {
    if (src.index == null || src.controller == null) return;
    if (identical(src, _preloadSlots.first)) return;
    final dst = _preloadSlots.first;
    final c = dst.controller;
    final i = dst.index;
    final s = dst.stream;
    final r = dst.retries;
    dst.controller = src.controller;
    dst.index = src.index;
    dst.stream = src.stream;
    dst.retries = src.retries;
    src.controller = c;
    src.index = i;
    src.stream = s;
    src.retries = r;
  }

  /// Get current video URL for sharing
  String? getCurrentVideoUrl() {
    if (_currentIndex < 0 || _currentIndex >= _items.length) return null;
    return _items[_currentIndex].url;
  }

  Map<String, String> _buildHeaders() {
    final site = widget.site;
    if (site != null) {
      final base = site.primaryHost.replaceAll(RegExp(r'/$'), '');
      return AppHttpHeaders.forMediaUrl(null, pageUrl: base);
    }
    switch (widget.kind) {
      case VideoFeedKind.x:
        return AppHttpHeaders.forMediaUrl(
          null,
          pageUrl: 'https://www.xvideos.com',
        );
      case VideoFeedKind.zhong:
        return {
          ...AppHttpHeaders.forMediaUrl(null, pageUrl: 'https://mitaohk.com'),
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        };
      case VideoFeedKind.hot:
      case VideoFeedKind.asian:
        return AppHttpHeaders.forMediaUrl(
          null,
          pageUrl: 'https://www.pornhub.com',
        );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _chrome ??= context.read<PlayerChrome>();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && !identical(route, _route)) {
      if (_route != null) {
        appRouteObserver.unsubscribe(this);
      }
      _route = route;
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void initState() {
    super.initState();
    _watchSession = WatchSession(context.read<WatchHistory>());
    WidgetsBinding.instance.addObserver(this);
    _muted = context.read<AppSettings>().muted;
    final genericVideoSite =
        widget.site != null &&
        SourceCatalog.usesRandomizedGenericFeed(widget.site!);
    final hasInitialItems = widget.initialItems.isNotEmpty;
    // 首页预热会为随机页站点暂存一个"计划页"快照（页码由预热随机选好，
    // 每次预热运行都不同）：消费它既保住随机性，又让首条视频是热的。没有
    // 计划页快照时维持原状 —— 清缓存随机起页；普通快照（无页码）不能吃，
    // 否则随机页会退化成固定第一页。
    final stagedSnap = hasInitialItems || !genericVideoSite
        ? null
        : FeedListCache.take(_cacheKey);
    final stagedUsable =
        stagedSnap != null &&
        stagedSnap.items.isNotEmpty &&
        stagedSnap.sourcePage != null;
    if (genericVideoSite && !stagedUsable) {
      // Native sources already randomize pages internally. Generic sites used
      // to always start at page 1 and restore the same cached list, making
      // every visit look identical.
      _genericPage = 1 + Random().nextInt(10);
      FeedListCache.clear(_cacheKey);
    }
    if (hasInitialItems) {
      _items.addAll(widget.initialItems);
      _seen.addAll(widget.initialItems.map((item) => item.viewkey));
      _currentIndex = widget.initialIndex.clamp(0, _items.length - 1);
      _loading = false;
      _genericPage = 2;
    }
    final snap = hasInitialItems
        ? null
        : (stagedUsable
              ? stagedSnap
              : (genericVideoSite ? null : FeedListCache.take(_cacheKey)));
    if (!hasInitialItems && snap != null && snap.items.isNotEmpty) {
      _items.addAll(snap.items);
      _seen.addAll(snap.seen);
      _currentIndex = snap.index.clamp(0, _items.length - 1);
      _loading = false;
      // 计划页快照：续抓从暂存页的下一页开始；普通快照沿用按条数推页。
      _genericPage = (genericVideoSite && snap.sourcePage != null)
          ? snap.sourcePage! + 1
          : ((_items.length + 29) ~/ 30) + 1;
      if (stagedUsable) {
        // 消费即清：计划页只服务本次进入；退出后本页会以普通快照（无页码）
        // 写回，下次进入随机页站点照旧重新随机，会话内不重放同一列表。
        FeedListCache.clear(_cacheKey);
      }
    }
    // autoStart 且无任何首屏数据时，首帧必然处于加载中：先把加载态立起来，
    // 否则首帧（postFrame 的 startPlaying 之前）会闪现「内容不存在(404)」。
    if (widget.autoStart && _items.isEmpty) {
      _loading = true;
    }
    _pageCtrl = PageController(initialPage: _currentIndex);
    _autoRotate = AutoRotateController(onAction: _onAutoRotate);
    _settings = context.read<AppSettings>();
    _autoRotate!.enabled = _settings!.autoRotate;
    _autoRotate!.listening = false;
    _settings!.addListener(_onSettingsChanged);
    // The background mirror probe can discover a reachable mirror after the
    // first feed load already failed — retry once when it concludes. Seed the
    // flag from the CURRENT value: a ValueNotifier does not replay its value
    // on addListener, and this screen is usually created while a probe run is
    // already in flight (probes start ~800ms after launch), which previously
    // left the retry dead for exactly the case it was built for.
    _probeRetryArmed = MirrorRanker.instance.probing.value;
    MirrorRanker.instance.probing.addListener(_onMirrorProbeChanged);
    if (widget.autoStart) {
      // Fire-and-forget prefetch for the first item so _playIndex hits a warm
      // detail cache and the player initialize is the only serial cost on
      // first frame (cuts 7s cold-start into ~2-3s on real networks).
      final firstIndex = _currentIndex;
      if (_items.isNotEmpty &&
          firstIndex >= 0 &&
          firstIndex < _items.length &&
          !_detailCache.containsKey(firstIndex)) {
        unawaited(_prefetchDetail(firstIndex));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) startPlaying();
      });
    }
  }

  void _onSettingsChanged() {
    final s = _settings;
    if (!mounted || s == null) return;
    _autoRotate?.enabled = s.autoRotate;
  }

  /// Mirror-probe follow-up: while the probe run is in flight we only arm a
  /// flag; when it flips false (probe concluded) and the feed is still sitting
  /// on a failed first load, retry the load once through the same [_loadMore]
  /// path the UI's retry button uses. A probe that finds a reachable mirror
  /// makes exactly this one retry succeed without user interaction.
  void _onMirrorProbeChanged() {
    if (MirrorRanker.instance.probing.value) {
      _probeRetryArmed = true;
      return;
    }
    if (!_probeRetryArmed) return;
    _probeRetryArmed = false;
    if (mounted &&
        _canRun &&
        _appInForeground &&
        _items.isEmpty &&
        _error != null &&
        !_loading &&
        !_loadingMore) {
      unawaited(_loadMore());
    }
  }

  @override
  void didPushNext() {
    _watchSession.leaving();
    _resumePlaybackOnRouteReturn =
        (_controller?.value.isPlaying ?? false) ||
        _pageLoading ||
        (_browserLiveUrl != null && !_livePaused);
    unawaited(pausePlayback(releasePlayers: false));
  }

  @override
  void didPopNext() {
    _active = true;
    if (!_resumePlaybackOnRouteReturn || !mounted) return;
    _resumePlaybackOnRouteReturn = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canRun) startPlaying();
    });
  }

  void _recordWatch(VideoItem item) {
    if (!_canRun || widget.site?.kind == SiteKind.live) return;
    _watchSession.started(
      item,
      siteId: _siteId,
      title: SavedVideo.hasChinese(_titleText)
          ? _titleText
          : _currentDetail?.title,
    );
  }

  void _syncAutoRotateListening() {
    final ar = _autoRotate;
    if (ar == null) return;
    final on = _canRun;
    ar.listening = on;
    if (on) {
      ar.start();
    } else {
      ar.stop();
    }
  }

  void _onAutoRotate(AutoRotateAction action, DeviceOrientation? side) {
    final chrome = _chrome;
    if (!_canRun || chrome == null) {
      _autoRotate?.rejectAction();
      return;
    }
    switch (action) {
      case AutoRotateAction.enterLandscape:
      case AutoRotateAction.switchSide:
        _autoRotate?.confirmAction(action, side: side);
        // ignore: unawaited_futures
        chrome
            .enterFullscreen(preferredOrientation: side)
            .then((_) {
              if (mounted) {
                setState(() {});
                _schedulePageResync();
              }
            })
            .catchError((_) {});
      case AutoRotateAction.exitLandscape:
        if (!chrome.immersive) {
          _autoRotate?.confirmAction(action);
          return;
        }
        _autoRotate?.confirmAction(action);
        // ignore: unawaited_futures
        chrome
            .exitFullscreen()
            .then((_) {
              if (mounted) {
                setState(() {});
                _schedulePageResync();
              }
            })
            .catchError((_) {});
    }
  }

  @override
  void dispose() {
    stopPlaybackImmediately();
    if (_items.isNotEmpty && widget.initialItems.isEmpty) {
      final idx = _currentIndex.clamp(0, _items.length - 1);
      FeedListCache.put(
        _cacheKey,
        FeedListSnapshot(
          items: List<VideoItem>.from(_items),
          seen: Set<String>.from(_seen),
          index: idx,
        ),
      );
    }
    if (widget.initialItems.isNotEmpty) {
      FeedListCache.clear(_cacheKey);
      _items.clear();
      _seen.clear();
      _detailCache.clear();
      _browserOnlyRetried.clear();
    }
    _settings?.removeListener(_onSettingsChanged);
    MirrorRanker.instance.probing.removeListener(_onMirrorProbeChanged);
    _settings = null;
    _autoRotate?.dispose();
    _autoRotate = null;
    if (_route != null) {
      appRouteObserver.unsubscribe(this);
      _route = null;
    }
    try {
      _chrome?.ensurePortraitChrome();
    } catch (_) {}
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    _loadMoreTimer?.cancel();
    _liveWatchdog?.cancel();
    _liveWatchdog = null;
    _sliderValue.dispose();
    _currentTime.dispose();
    _totalTime.dispose();
    _speedLabel.dispose();
    _pageCtrl.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  void stopPlaybackImmediately({bool leavingScreen = true}) {
    _watchSession.leaving();
    _active = false;
    if (leavingScreen) {
      _appInForeground = false;
    }
    _loadSeq++;
    _lifecycleEpoch++;
    _resumePlaybackOnRouteReturn = false;
    _resumePlaybackOnForeground = false;
    _progressTimer?.cancel();
    _progressTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _loadMoreTimer?.cancel();
    _loadMoreTimer = null;
    _liveWatchdog?.cancel();
    _liveWatchdog = null;
    _autoRotate?.syncLandscapeMode(false);
    _autoRotate?.listening = false;
    _autoRotate?.stop();
    if (_browserLiveUrl != null) {
      unawaited(StripchatLiveView.pauseLive().catchError((_) {}));
    }
    _browserLiveUrl = null;
    _browserIsStripchat = false;
    _livePaused = false;

    final players = <VideoPlayerController>[
      if (_controller != null) _controller!,
      if (_frozenController != null) _frozenController!,
      ..._initializingControllers,
    ];
    _controller = null;
    _frozenController = null;
    _frozenIndex = null;
    for (final slot in _preloadSlots) {
      _disposePreloadSlot(slot);
    }
    _initializingControllers.clear();
    for (final player in players.toSet()) {
      unawaited(_mutePauseDispose(player));
    }
    WakelockPlus.disable();
  }

  Future<void> _mutePauseDispose(VideoPlayerController player) async {
    try {
      await player.setVolume(0);
    } catch (_) {}
    try {
      await player.pause();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
  }

  void _disposePreloadSync() {
    for (final slot in _preloadSlots) {
      _disposePreloadSlot(slot);
    }
  }

  void _disposeInitializingPlayersSync() {
    final players = List<VideoPlayerController>.from(_initializingControllers);
    _initializingControllers.clear();
    for (final player in players) {
      unawaited(player.dispose().catchError((_) {}));
    }
  }

  VideoPlayerController _createNetworkPlayer(
    StreamQuality stream,
    String pageUrl,
  ) {
    final mediaUrl = stream.url;
    final player = VideoPlayerController.networkUrl(
      Uri.parse(mediaUrl),
      httpHeaders: {
        ..._httpHeaders,
        ...AppHttpHeaders.forMediaUrl(
          mediaUrl,
          pageUrl: stream.referer ?? pageUrl,
        ),
        ...stream.headers,
      },
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
    );
    PlaybackSolo.track(player);
    _initializingControllers.add(player);
    return player;
  }

  void _cancelBackgroundWork() {
    _preloadCycle++;
    // Reset the wave marker so a resumed app re-arms preloading instead of
    // short-circuiting on the stale (cycle, index) guard.
    _preloadWaveIndex = -1;
    _progressTimer?.cancel();
    _progressTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _loadMoreTimer?.cancel();
    _loadMoreTimer = null;
    _liveWatchdog?.cancel();
    _liveWatchdog = null;
    context.read<PhubApi>().cancelRequests('app backgrounded');
    context.read<XvideosApi>().cancelRequests('app backgrounded');
    context.read<MitaoApi>().cancelRequests('app backgrounded');
    context.read<HuangGuoApi>().cancelRequests('app backgrounded');
    context.read<GenericSiteApi>().cancelRequests('app backgrounded');
    _disposeInitializingPlayersSync();
    _disposePreloadSync();
  }

  Future<void> _toggleFullscreen() async {
    final chrome = context.read<PlayerChrome>();
    try {
      if (chrome.immersive) {
        await chrome.exitFullscreen();
        _autoRotate?.syncLandscapeMode(false, fromUser: true);
      } else {
        final side = _autoRotate?.lastSide;
        await chrome.enterFullscreen(preferredOrientation: side);
        _autoRotate?.syncLandscapeMode(true, fromUser: true, side: side);
      }
      if (mounted) {
        setState(() {});
        _schedulePageResync();
      }
    } catch (_) {
      // Orientation/fullscreen channel can throw mid-transition; never let it
      // surface as an unhandled async error.
    }
  }

  /// RotatedBox landscape changes PageView viewport extent; pixel offset then
  /// maps to the wrong page (often 0). Re-pin to [_currentIndex] after layout.
  void _schedulePageResync() {
    void pin() {
      if (!mounted || !_pageCtrl.hasClients) return;
      final i = _currentIndex.clamp(
        0,
        (_items.isEmpty ? 1 : _items.length) - 1,
      );
      if (_items.isEmpty) return;
      _resyncingPage = true;
      try {
        _pageCtrl.jumpToPage(i);
      } catch (_) {}
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _resyncingPage = false;
          return;
        }
        if (_pageCtrl.hasClients) {
          final p = _pageCtrl.page?.round();
          if (p != null && p != i) {
            try {
              _pageCtrl.jumpToPage(i);
            } catch (_) {}
          }
        }
        _resyncingPage = false;
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => pin());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      if (!_appInForeground) return;
      _watchSession.leaving();
      _appInForeground = false;
      _resumePlaybackOnForeground =
          (_controller?.value.isPlaying ?? false) ||
          _pageLoading ||
          (_browserLiveUrl != null && !_livePaused);
      _lifecycleEpoch++;
      _loadSeq++;
      _autoRotate?.listening = false;
      _autoRotate?.stop();
      _cancelBackgroundWork();
      final controller = _controller;
      if (controller != null) {
        unawaited(controller.pause().catchError((_) {}));
      }
      if (_browserLiveUrl != null) {
        unawaited(StripchatLiveView.pauseLive());
      }
      WakelockPlus.disable();
      // iOS freezes progress in background — never treat as stall on return.
      _stallTicks = 0;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 8000;
    } else if (state == AppLifecycleState.resumed) {
      _appInForeground = true;
      _stallTicks = 0;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 8000;
      if (!_active) return;
      _syncAutoRotateListening();
      if (_resumePlaybackOnForeground) {
        _resumePlaybackOnForeground = false;
        startPlaying();
      }
    }
  }

  void _restartPreloading() {
    if (!_canRun || _items.isEmpty) return;
    if (_preloadCycle == _loadSeq && _preloadWaveIndex == _currentIndex) {
      return;
    }
    _preloadCycle = _loadSeq;
    _preloadWaveIndex = _currentIndex;
    unawaited(_runPreloadCycle(_loadSeq));
  }

  Future<void> _runPreloadCycle(int seq) async {
    // Details are cheap HTML fetches — start them all up front in parallel so
    // each fill finds a warm detail.
    for (var slot = 0; slot < _preloadSlotCount; slot++) {
      final index = _currentIndex + slot + 1;
      if (index >= _items.length) break;
      unawaited(_prefetchDetail(index));
    }
    // Media fills are heavy (full decoder init + buffer) — run them ONE at a
    // time so background prebuffering never starves the video that is
    // actually on screen (stall → auto-lower would otherwise be triggered by
    // our own preloads).
    for (var slot = 0; slot < _preloadSlotCount; slot++) {
      if (seq != _loadSeq || !_canRun) return;
      final index = _currentIndex + slot + 1;
      if (index >= _items.length) return;
      try {
        await _detailFor(index);
      } catch (_) {
        continue; // No detail (failed/unavailable) → nothing to preload.
      }
      if (seq != _loadSeq || !_canRun) return;
      try {
        await _fillPreloadSlot(slot, index);
      } catch (_) {}
    }
  }

  void startPlaying() {
    _active = true;
    _resumePlaybackOnRouteReturn = false;
    if (!_appInForeground) return;
    final immersive = _chrome?.immersive ?? false;
    _autoRotate?.syncLandscapeMode(
      immersive,
      side: immersive ? _chrome?.landscapeSide : null,
    );
    _syncAutoRotateListening();
    if (_browserLiveUrl != null) {
      unawaited(StripchatLiveView.resumeLive());
      if (_items.isNotEmpty) {
        _watchSession.resumed(
          _items[_currentIndex],
          siteId: _siteId,
          title: _currentDetail?.title,
        );
      }
      if (_livePaused && mounted) {
        setState(() => _livePaused = false);
      } else {
        _livePaused = false;
      }
      WakelockPlus.enable();
      // 后台/路由往返会取消看门狗（_cancelBackgroundWork / pausePlayback），
      // 回到前台若不重新布防，WebView 直播卡壳后就没有 12 秒兜底踢恢复了。
      _startLiveWatchdog();
      return;
    }
    if (_items.isEmpty) {
      if (!_loadingMore) {
        setState(() => _loading = true);
        _loadMore();
      }
      return;
    }
    if (_controller != null && _controller!.value.isInitialized) {
      // pausePlayback() muted the controller before pausing; re-apply the
      // user's mute preference or a route-return resumes silently forever.
      final c = _controller!;
      unawaited(c.setVolume(_muted ? 0 : 1).catchError((_) {}));
      PlaybackSolo.enforceSolo(c);
      unawaited(
        c
            .play()
            .then((_) {
              if (_canRun && identical(c, _controller) && _items.isNotEmpty) {
                _recordWatch(_items[_currentIndex]);
              }
            })
            .catchError((_) {}),
      );
      _startProgressTimer();
      _restartPreloading();
      WakelockPlus.enable();
      return;
    }
    _playIndex(_currentIndex);
  }

  Future<void> pausePlayback({bool releasePlayers = true}) async {
    _active = false;
    _autoRotate?.syncLandscapeMode(false);
    _syncAutoRotateListening();
    _loadSeq++;
    _lifecycleEpoch++;
    _cancelBackgroundWork();
    final c = _controller;
    final hadBrowserLive = _browserLiveUrl != null;
    // 静音与暂停必须各自独立兜底：合在一个 try 里时，setVolume 一旦抛
    // （平台异常被吞），pause 被跳过，一个仍在出声的控制器被留下继续播。
    if (c != null) {
      try {
        await c.setVolume(0);
      } catch (_) {}
      try {
        await c.pause();
      } catch (_) {}
    }
    final frozen = _frozenController;
    _frozenController = null;
    _frozenIndex = null;
    if (frozen != null) {
      try {
        await frozen.pause();
      } catch (_) {}
      try {
        await frozen.dispose();
      } catch (_) {}
    }
    if (hadBrowserLive) {
      await StripchatLiveView.pauseLive();
    }
    WakelockPlus.disable();
    if (releasePlayers) {
      _controller = null;
      _browserLiveUrl = null;
      _browserIsStripchat = false;
    }
    if (releasePlayers && c != null) {
      try {
        await c.dispose();
      } catch (_) {}
    }
  }

  bool get _useGeneric {
    final s = widget.site;
    if (s == null) return false;
    return s.id != 'pornhub' &&
        s.id != 'xvideos' &&
        s.id != 'mitao' &&
        s.id != 'huangguo';
  }

  Future<List<VideoItem>> _fetchBatch({required bool isCold}) async {
    // Cold: few URLs, fail fast (less spinner). Warm: more variety.
    final limit = isCold ? 10 : 30;
    final maxUrls = isCold ? 2 : 5;
    if (widget.site?.id == 'huangguo' && widget.site != null) {
      final requestedPage = _genericPage;
      final list = await context.read<HuangGuoApi>().fetchFeed(
        tagId: widget.tagId ?? 'duanju',
        page: requestedPage,
        exclude: _seen,
        limit: limit,
      );
      if (requestedPage == _genericPage) {
        // Advance on every successful fetch — an all-duplicate page (every
        // item filtered out by exclude) must still move the counter forward,
        // otherwise load-more re-requests the same page forever.
        _genericPage++;
      }
      return list;
    }
    if (_useGeneric && widget.site != null) {
      final requestedPage = _genericPage;
      final genericApi = context.read<GenericSiteApi>();
      final site = widget.site!;
      final tagId = widget.tagId ?? 'hot';
      final randomize = SourceCatalog.usesRandomizedGenericFeed(site);
      List<VideoItem> list;
      try {
        list = await genericApi.fetchFeed(
          site,
          tagId: tagId,
          page: requestedPage,
          exclude: _seen,
          limit: limit,
        );
      } catch (_) {
        if (!randomize || !isCold || requestedPage == 1) rethrow;
        // Some smaller sites have fewer pages. Randomization must never turn
        // a working source into an error, so retry its first page once.
        list = await genericApi.fetchFeed(
          site,
          tagId: tagId,
          page: 1,
          exclude: _seen,
          limit: limit,
        );
        _genericPage = 1;
      }
      if (randomize) list.shuffle();
      if (requestedPage == _genericPage) {
        // Advance even when dedupe left nothing — same stall as above.
        _genericPage++;
      } else if (list.isNotEmpty && _genericPage == 1) {
        _genericPage = 2;
      }
      return list;
    }
    switch (widget.kind) {
      case VideoFeedKind.asian:
        return context.read<PhubApi>().fetchAsian(
          exclude: _seen,
          limit: limit,
          maxUrls: maxUrls,
        );
      case VideoFeedKind.hot:
        if (widget.tagId == 'new') {
          // "新" tab: newest uploads (o=cm), not the same trending feed as 热.
          return context.read<PhubApi>().fetchNewest(
            exclude: _seen,
            limit: limit,
            maxUrls: maxUrls,
          );
        }
        return context.read<PhubApi>().fetchRecommend(
          exclude: _seen,
          limit: limit,
          maxUrls: maxUrls,
        );
      case VideoFeedKind.x:
        return context.read<XvideosApi>().fetchFeed(
          exclude: _seen,
          limit: limit,
          maxUrls: maxUrls,
        );
      case VideoFeedKind.zhong:
        return context.read<MitaoApi>().fetchZhong(
          exclude: _seen,
          limit: limit,
          maxPages: maxUrls,
        );
    }
  }

  Future<VideoDetail> _fetchDetail(String url) {
    // Prefer host-based adapters when FreePorn (or other directories) link out.
    final host = Uri.tryParse(url)?.host ?? '';
    bool matchesHost(String domain) =>
        host == domain || host.endsWith('.$domain');
    if (widget.site?.id == 'huangguo' || host.contains('huangguoai')) {
      return context.read<HuangGuoApi>().getVideoDetail(url);
    }
    if (matchesHost('xvideos.com') || matchesHost('xvideos.es')) {
      return context.read<XvideosApi>().getVideoDetail(url);
    }
    if (matchesHost('mitaohk.com')) {
      return context.read<MitaoApi>().getVideoDetail(url);
    }
    if (matchesHost('pornhub.com') || matchesHost('pornhub.org')) {
      return context.read<PhubApi>().getVideoDetail(url);
    }
    if (_useGeneric && widget.site != null) {
      // If the card points at another built-in site, parse with that site's rules.
      final hostSite = SourceCatalog.videoSiteForHost(host);
      return context.read<GenericSiteApi>().getVideoDetail(
        hostSite ?? widget.site!,
        url,
      );
    }
    if (widget.kind == VideoFeedKind.x) {
      return context.read<XvideosApi>().getVideoDetail(url);
    }
    if (widget.kind == VideoFeedKind.zhong) {
      return context.read<MitaoApi>().getVideoDetail(url);
    }
    if (widget.kind == VideoFeedKind.hot ||
        widget.kind == VideoFeedKind.asian) {
      return context.read<PhubApi>().getVideoDetail(url);
    }
    return context.read<GenericSiteApi>().getCustomDetail(url);
  }

  Future<void> _loadMore() async {
    if (widget.initialItemsOnly || _loadingMore || !_appInForeground) return;
    final lifecycleEpoch = _lifecycleEpoch;
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    final isCold = _items.isEmpty;
    try {
      var list = await _fetchBatch(isCold: isCold);
      if (list.isEmpty && isCold) {
        list = await _fetchBatch(isCold: false);
      }
      if (!mounted || !_appInForeground || lifecycleEpoch != _lifecycleEpoch) {
        _discardStaleLoad();
        return;
      }
      final addedStart = _items.length;
      for (final item in list) {
        if (_seen.add(item.viewkey)) _items.add(item);
      }
      final addedCount = _items.length - addedStart;
      if (addedCount > 0) {
        _emptyColdRetries = 0;
      } else if (isCold) {
        _emptyColdRetries++;
      }
      _trimItemsWindow();
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _loading = false;
        if (_items.isEmpty) {
          _error = '内容不存在(404)';
        }
      });
      // PH / X titles are English — batch translate after list load.
      // 裁剪会把索引整体左移:按"新增条数从尾部反推"才能对准本批新条目,
      // 用裁剪前的旧长度会空跑甚至翻不出本批标题。
      final translateStart = (_items.length - addedCount).clamp(
        0,
        _items.length,
      );
      if (widget.kind != VideoFeedKind.zhong &&
          widget.site?.kind != SiteKind.live &&
          _items.length > translateStart) {
        // ignore: unawaited_futures
        _translateItemsRange(translateStart);
      }
      // First list landed: warm the details of the first items right away —
      // the imminent first play reuses the same in-flight fetch via
      // _detailFor, and the next swipes hit a warm cache.
      if (_controller == null && _browserLiveUrl == null && _canRun) {
        for (var i = 0; i < 3 && i < _items.length; i++) {
          unawaited(_prefetchDetail(i));
        }
      }
      if (_canRun &&
          _items.isNotEmpty &&
          _controller == null &&
          _browserLiveUrl == null) {
        _playIndex(_currentIndex.clamp(0, _items.length - 1));
      }
      if (isCold && _items.length < 20 && _emptyColdRetries < 3 && _canRun) {
        _loadMoreTimer?.cancel();
        _loadMoreTimer = Timer(const Duration(seconds: 1), () {
          if (_canRun) _loadMore();
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (!_appInForeground || lifecycleEpoch != _lifecycleEpoch) {
        _discardStaleLoad();
        return;
      }
      final showListError = _items.isEmpty;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (showListError) {
          _error = PlaybackHelpers.friendlyError(e);
        }
      });
      // Side effects (toast) must stay outside the setState closure.
      if (!showListError) {
        PlaybackHelpers.toast(
          context,
          '加载更多失败：${PlaybackHelpers.friendlyError(e)}',
        );
      }
    }
  }

  void _discardStaleLoad() {
    _loading = false;
    _loadingMore = false;
    if (!_canRun || _items.isNotEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canRun && !_loadingMore && _items.isEmpty) {
        unawaited(_loadMore());
      }
    });
  }

  /// Auto-skip is an always-on behavior (previously toggleable in settings).
  /// Gives up after [_consecutiveFailures] reaches 3 so a dead feed (no
  /// network / every detail failing) parks instead of looping forever.
  void _scheduleSkipToNext(int fromIndex, {String? message}) {
    if (!_canRun) return;
    _consecutiveFailures++;
    if (_items.length < 2) {
      if (mounted) setState(() => _pageLoading = false);
      PlaybackHelpers.toast(context, message ?? '当前频道无信号');
      return;
    }
    if (_consecutiveFailures >= 3) {
      if (mounted) setState(() => _pageLoading = false);
      PlaybackHelpers.toast(context, message ?? '当前频道无信号，已停止自动切换');
      return;
    }
    final next = (fromIndex + 1) % _items.length;
    PlaybackHelpers.toast(context, message ?? '当前频道无信号，正在切换下一个。');
    _retryTimer?.cancel();
    final epoch = _itemsEpoch;
    _retryTimer = Timer(const Duration(milliseconds: 700), () {
      if (_canRun && mounted) {
        // _onPageChanged 不取消本定时器：用户在 700ms 内手动滑走时必须以
        // PageView 实际所在页为准，否则会把播放强行拉回计划里的旧条目、
        // 冻结用户正在看的那条（只剩声音在跑）。
        final page = _pageCtrl.hasClients ? _pageCtrl.page?.round() : null;
        if (page != null && page != fromIndex) return;
        // 窗口重基后 fromIndex/next 已指向别的条目，作废本次计划。
        if (epoch != _itemsEpoch) return;
        _playIndex(next);
      }
    });
  }

  Future<void> _exitAfterStopping() async {
    if (_exiting) return;
    _exiting = true;
    stopPlaybackImmediately();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  /// Shared in-flight detail fetches so concurrent callers (initState
  /// prefetch, play path, preload wave, list-landed prefetch) reuse ONE
  /// network round-trip per index instead of racing duplicate requests.
  final Map<int, Future<VideoDetail>> _inflightDetails = {};

  /// Resolve the detail for [index]: cache hit → in-flight hit → fetch.
  ///
  /// The commit back into [_detailCache] is guarded by the item URL captured
  /// at start: a list rebase (index shift) mid-fetch must never attach the
  /// result to a different video. Callers awaiting the future always get the
  /// correct detail for the item they asked about.
  Future<VideoDetail> _detailFor(int index) {
    final cached = _detailCache[index];
    if (cached != null) return Future.value(cached);
    final inFlight = _inflightDetails[index];
    if (inFlight != null) return inFlight;
    if (index < 0 || index >= _items.length) {
      return Future.error(StateError('detail index out of range: $index'));
    }
    final url = _items[index].url;
    // The home screen may have prefetched this detail while the user was
    // still picking a card — consume it and skip the network entirely.
    final prewarmed = FeedDetailCache.take(url);
    if (prewarmed != null) {
      _detailCache[index] = prewarmed;
      return Future.value(prewarmed);
    }
    late final Future<VideoDetail> future;
    future = _fetchDetail(url)
        .then((detail) {
          if (mounted &&
              identical(_inflightDetails[index], future) &&
              index < _items.length &&
              _items[index].url == url) {
            _detailCache[index] = detail;
          }
          return detail;
        })
        .whenComplete(() {
          if (identical(_inflightDetails[index], future)) {
            _inflightDetails.remove(index);
          }
        });
    _inflightDetails[index] = future;
    return future;
  }

  /// 缓存详情只有 WebView 兜底地址（没有原生流）时，在真正开网页前重抓一次。
  ///
  /// 这种详情几乎都来自一次瞬时抽取失败（或首页旧预取）：以前播放页直接
  /// 信缓存开 WebView，用户只能退出重进清缓存才恢复原生播放。这里每个
  /// 条目最多重试一次；重试仍失败才走网页兜底。直播站不重试（离线判定
  /// 需要尽快出结果）。
  Future<VideoDetail> _refreshBrowserOnlyDetail(
    int index,
    VideoItem item,
    VideoDetail detail,
  ) async {
    if (detail.streams.isNotEmpty) return detail;
    if (detail.browserPlaybackUrl?.isNotEmpty != true) return detail;
    if (widget.site?.kind == SiteKind.live) return detail;
    if (!_browserOnlyRetried.add(item.url)) return detail;
    try {
      final fresh = await _fetchDetail(
        item.url,
      ).timeout(const Duration(seconds: 5));
      if (fresh.streams.isNotEmpty &&
          !fresh.countryBlocked &&
          !fresh.unavailable) {
        if (mounted &&
            index < _items.length &&
            _items[index].viewkey == item.viewkey) {
          _detailCache[index] = fresh;
        }
        return fresh;
      }
      return fresh.browserPlaybackUrl?.isNotEmpty == true ? fresh : detail;
    } catch (_) {
      return detail;
    }
  }

  /// Fire-and-forget prefetch that also works before _active is set (e.g.
  /// from initState). Shares its network request with every other caller via
  /// [_detailFor], so prefetch + immediate play costs exactly one fetch.
  Future<void> _prefetchDetail(int index) async {
    // Allow prefetch before startPlaying() flips _active: the whole point is
    // warming the detail cache while the first frame is still building. Only
    // a detached widget or a backgrounded app cancels it.
    if (!mounted || !_appInForeground || widget.site?.isStripchat == true) {
      return;
    }
    if (index < 0 || index >= _items.length) return;
    if (_detailCache.containsKey(index)) return;
    try {
      final d = await _detailFor(index);
      // Only caches are touched here — safe before _active.
      if (d.countryBlocked || d.unavailable) return;
      _prunePageState(_currentIndex);
    } catch (_) {
      // Ignore errors in prefetch
    }
  }

  void _trimPreloadState(int currentIndex) {
    _ensurePreloadSlots();
    final minKeep = currentIndex + 1;
    final maxKeep = currentIndex + _preloadSlotCount;
    for (final slot in _preloadSlots) {
      final idx = slot.index;
      final keep = idx != null && idx >= minKeep && idx <= maxKeep;
      if (!keep) _disposePreloadSlot(slot);
    }
  }

  void _disposePreload() {
    for (final slot in _preloadSlots) {
      _disposePreloadSlot(slot);
    }
  }

  /// Fill [slotIdx] with a prepared controller for [index]. Guarded by
  /// slot.inFlight so a late retry/wave can never double-start a fill and
  /// leak the first initialized decoder.
  Future<void> _fillPreloadSlot(int slotIdx, int index) async {
    _ensurePreloadSlots();
    if (slotIdx < 0 || slotIdx >= _preloadSlots.length) return;
    final slot = _preloadSlots[slotIdx];
    if (slot.inFlight) return;
    slot.inFlight = true;
    try {
      while (true) {
        if (!_canRun ||
            index < 0 ||
            index >= _items.length ||
            index == _currentIndex) {
          return;
        }
        if (slot.index == index && slot.controller != null) return;
        final seq = _loadSeq;
        final detail = _detailCache[index];
        if (detail == null) return;
        if (detail.countryBlocked || detail.unavailable) return;
        final cap = _effectiveQualityCap;
        final stream =
            PlaybackHelpers.pickStream(detail, cap) ?? detail.bestStream;
        if (stream == null) return;
        if (slot.index == index &&
            slot.controller != null &&
            slot.stream?.url == stream.url) {
          return;
        }
        final existing = slot.controller;
        final existingIndex = slot.index;
        slot.controller = null;
        slot.index = null;
        slot.stream = null;
        slot.retries = 0;
        if (existing != null && existingIndex != index) {
          // ignore: unawaited_futures
          existing.pause().catchError((_) {}).whenComplete(() {
            try {
              existing.dispose();
            } catch (_) {}
          });
        }
        if (seq != _loadSeq || !_canRun) return;
        final player = _createNetworkPlayer(stream, detail.url);
        try {
          await player.initialize().timeout(const Duration(seconds: 8));
          _initializingControllers.remove(player);
          if (PlaybackHelpers.isLikelyPreview(
            player,
            detail,
            siteId: widget.site?.id,
            isLive: widget.site?.kind == SiteKind.live,
          )) {
            await player.dispose();
            return;
          }
          slot.retries = 0;
        } catch (e) {
          _initializingControllers.remove(player);
          // Retry up to 2 times for transient failures
          if (slot.retries < 2 && seq == _loadSeq && _canRun) {
            slot.retries++;
            try {
              await player.dispose();
            } catch (_) {}
            await Future.delayed(Duration(milliseconds: 300 * slot.retries));
            continue;
          }
          try {
            await player.dispose();
          } catch (_) {}
          return;
        }
        if (seq != _loadSeq || !_canRun) {
          try {
            await player.dispose();
          } catch (_) {}
          return;
        }
        slot.controller = player;
        slot.index = index;
        slot.stream = stream;
        try {
          await player.pause();
          unawaited(player.setVolume(0).catchError((_) {}));
        } catch (_) {}
        return;
      }
    } finally {
      slot.inFlight = false;
    }
  }

  /// Failure-safe play: any error escaping the play path (e.g. a stale
  /// controller state on a rapid swipe) must never surface as an unhandled
  /// async error from a Timer/PageView callback — that kills the whole feed.
  Future<void> _playIndex(int index, {Duration? resumeFrom}) async {
    try {
      await _playIndexInner(index, resumeFrom: resumeFrom);
    } catch (e) {
      debugPrint('ePickle _playIndex error: $e');
      if (mounted) {
        try {
          setState(() => _pageLoading = false);
        } catch (_) {}
      }
    }
  }

  Future<void> _playIndexInner(int index, {Duration? resumeFrom}) async {
    if (!_canRun || index < 0 || index >= _items.length) return;
    final seq = ++_loadSeq;
    final item = _items[index];
    // 归一化续播点：Duration.zero 等价于"从头播"，按无续播处理。
    final resume = (resumeFrom != null && resumeFrom > Duration.zero)
        ? resumeFrom
        : null;

    if (widget.site?.isStripchat == true) {
      // The browser path already releases all native decoders. Do not wait
      // for a redundant disposal before creating the room view.
      final sourceUri = Uri.tryParse(item.url);
      final roomSegments =
          sourceUri?.pathSegments
              .where((segment) => segment.trim().isNotEmpty)
              .toList() ??
          const <String>[];
      final room = roomSegments.isEmpty ? null : roomSegments.last;
      if (room == null || !RegExp(r'^[a-zA-Z0-9_-]{3,60}$').hasMatch(room)) {
        setState(() {
          _pageLoading = false;
          _browserLiveUrl = null;
          _browserIsStripchat = false;
          _livePaused = false;
        });
        PlaybackHelpers.toast(context, 'Stripchat 主播房间地址无效');
        return;
      }
      await _playInAppBrowser(
        index: index,
        item: item,
        // Build the in-app-browser room page on the site's fastest mirror so
        // the WebRTC room loads via the same fast route as its card.
        pageUrl: '${MirrorRanker.instance.preferredBase(widget.site!)}/$room',
        title: item.title,
        live: true,
        stripchat: true,
      );
      return;
    }

    _browserLiveUrl = null;
    _browserIsStripchat = false;
    _livePaused = false;

    // Check if we have this index preloaded in any slot
    VideoPlayerController? preloaded;
    VideoDetail? preloadDetail;
    StreamQuality? preloadStream;
    int? frozenTargetHeight;
    int preloadSlot = -2; // -1 frozen, >=0 preload slot index
    _ensurePreloadSlots();

    if (_frozenIndex == index &&
        _frozenController != null &&
        _frozenController!.value.isInitialized) {
      preloaded = _frozenController!;
      preloadDetail = _detailCache[index];
      frozenTargetHeight = _frozenStreamHeight;
      preloadSlot = -1;
    } else {
      for (var i = 0; i < _preloadSlots.length; i++) {
        final s = _preloadSlots[i];
        final c = s.controller;
        if (s.index == index && c != null && c.value.isInitialized) {
          preloaded = c;
          preloadDetail = _detailCache[index];
          preloadStream = s.stream;
          preloadSlot = i;
          break;
        }
      }
    }

    if (preloaded != null) {
      final previous = _controller;
      final previousIndex = _currentIndex;
      final previousHeight = _currentStreamHeight;
      _controller = null;

      // Clear the slot that was used
      if (preloadSlot == -1) {
        _frozenController = null;
        _frozenIndex = null;
        preloadStream = null;
      } else if (preloadSlot >= 0) {
        final s = _preloadSlots[preloadSlot];
        s.controller = null;
        s.index = null;
        s.stream = null;
      }

      if (previous != null && !identical(previous, preloaded)) {
        await _freezePrevious(previous, previousIndex, previousHeight);
      }
      if (seq != _loadSeq || !_canRun || !mounted) {
        try {
          await preloaded.dispose();
        } catch (_) {}
        return;
      }
      _currentDetail = preloadDetail;
      _currentIndex = index;
      _currentStreamHeight = preloadSlot == -1
          ? (frozenTargetHeight ?? 0)
          : (preloadStream?.height ?? 0);
      _stallTicks = 0;
      // See non-preloaded path: keep the per-item flag while an auto-lowered
      // quality cap is pinned so stalls cannot cascade further down.
      if (_sessionQualityCap == null) _stallLoweredForItem = false;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 4000;
      final settings = context.read<AppSettings>();
      _muted = settings.muted;
      unawaited(preloaded.setVolume(_muted ? 0 : 1).catchError((_) {}));
      if (seq != _loadSeq || !_canRun) {
        try {
          await preloaded.dispose();
        } catch (_) {}
        return;
      }
      if (!mounted) return;
      _controller = preloaded;
      final dur = PlaybackHelpers.effectiveDuration(
        preloaded,
        fallbackSec: preloadDetail?.durationSec ?? 0,
      );
      final title = preloadDetail?.title ?? item.title;
      final speed = preloadStream != null
          ? PlaybackHelpers.estimateBaseSpeed(preloadStream.height)
          : 1500;
      setState(() {
        _pageLoading = false;
        _titleText = title;
        _baseSpeed = speed;
      });
      _totalTime.value = PlaybackHelpers.fmtDuration(dur);
      // A fresh decoder starts at 0:00 as far as the platform is concerned.
      _resetPlayheadTracking();
      if (resume != null) {
        // Quality switch / auto-lower reusing this slot: the viewer's playhead
        // must come along. Without this the pooled controller silently played
        // from 0:00 (both a pinned seek and skip-intro are wrong here).
        _pinPlayhead(resume, dur);
      } else {
        _sliderValue.value = 0;
        _currentTime.value = '0:00';
      }
      // Don't carry the previous video's speed label into this one.
      _speedLabel.value = '';
      _lastSpeedLabel = '';
      if (resume == null && preloadDetail != null) {
        unawaited(
          PlaybackHelpers.skipIntroFromSettings(
            preloaded,
            settings,
            fallbackDurationSec: preloadDetail.durationSec,
          ),
        );
      }
      if (resume != null) {
        try {
          await preloaded.seekTo(resume).timeout(const Duration(seconds: 4));
          if (!mounted || !identical(preloaded, _controller)) return;
        } catch (_) {}
      }
      PlaybackSolo.enforceSolo(preloaded);
      await preloaded.play();
      if (seq != _loadSeq || !_canRun) {
        if (identical(_controller, preloaded)) _controller = null;
        // A newer play may have already frozen this controller into the
        // frozen slot while we awaited play(); disposing it here would poison
        // that slot with a dead controller. Only dispose when we still own it.
        if (!identical(_frozenController, preloaded)) {
          try {
            await preloaded.dispose();
          } catch (_) {}
        }
        return;
      }
      if (resume != null) {
        unawaited(_confirmResume(preloaded, resume));
      }
      _recordWatch(item);
      _startProgressTimer();
      WakelockPlus.enable();
      _consecutiveFailures = 0;
      if (preloadDetail != null) {
        // ignore: unawaited_futures
        _translateTitleOnly(preloadDetail.title);
      }
      if (mounted) setState(() {});

      // If slot 0 was consumed, shift any slot already holding index+1 into
      // slot 0 so the buffered controller survives the reshuffle; then re-run
      // the preload wave (details parallel, media sequential) for the window
      // after the new current index.
      if (_preloadSlots.isNotEmpty && _preloadSlots.first.index != index + 1) {
        for (var i = 1; i < _preloadSlots.length; i++) {
          if (_preloadSlots[i].index == index + 1) {
            _promoteSlot(_preloadSlots[i]);
            break;
          }
        }
      }
      _restartPreloading();

      _trimPreloadState(index);

      // Clean up old detail cache to prevent memory growth
      _prunePageState(index);
      return;
    }

    _trimPreloadState(index);

    final previous = _controller;
    final previousIndex = _currentIndex;
    final previousHeight = _currentStreamHeight;
    _controller = null;
    if (previous != null) {
      await _freezePrevious(previous, previousIndex, previousHeight);
    }

    if (seq != _loadSeq || !_canRun || !mounted) return;
    setState(() {
      _pageLoading = true;
      _currentIndex = index;
      _titleText = item.title;
    });
    _speedLabel.value = '';
    _lastSpeedLabel = '';
    if (resume == null) {
      _totalTime.value = '0:00';
      _sliderValue.value = 0;
      _currentTime.value = '0:00';
    } else {
      // 续播重载（切清晰度 / 卡顿自动降档）期间进度条、时间与总时长都保持
      // 原样，不掉回 0:00 —— 否则用户看到的就是"重新载入了视频"。
      _pinPlayhead(resume);
    }

    VideoDetail detail;
    try {
      // Shares the in-flight fetch with the initState/list prefetch — no
      // duplicate request when play starts while a prefetch is running.
      detail = await _detailFor(index).timeout(const Duration(seconds: 8));
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() => _pageLoading = false);
      PlaybackHelpers.toast(
        context,
        '详情加载失败：${PlaybackHelpers.friendlyError(e)}',
      );
      _scheduleSkipToNext(index);
      return;
    }
    if (seq != _loadSeq || !_canRun || !mounted) {
      // 播放被作废(裁剪重基/生命周期)时必须清掉本条播放挂起的加载态,
      // 否则该页的菊花永久旋转,没有任何自愈路径。
      if (mounted && _pageLoading) {
        setState(() => _pageLoading = false);
      }
      return;
    }

    if (detail.countryBlocked) {
      setState(() => _pageLoading = false);
      _scheduleSkipToNext(index, message: '该视频在当前地区不可用，正在切换下一个。');
      return;
    }
    if (detail.unavailable) {
      setState(() => _pageLoading = false);
      _scheduleSkipToNext(index, message: '视频标记为不可用，正在切换下一个。');
      return;
    }

    // 缓存里只有"网页可播"的详情时先重抓一次原生流，避免瞬时抽取失败被
    // 永久当成只能开 WebView（退出重进才恢复的老 bug）。
    detail = await _refreshBrowserOnlyDetail(index, item, detail);
    if (seq != _loadSeq || !_canRun || !mounted) return;

    _restartPreloading();

    final settings = context.read<AppSettings>();

    // Plan A: real streams first; empty streams → in-app WebView page.
    if (detail.prefersBrowserPlayer || detail.streams.isEmpty) {
      _webviewFallbackStreak++;
      final page = detail.browserPlaybackUrl?.trim().isNotEmpty == true
          ? detail.browserPlaybackUrl!.trim()
          : item.url;
      await _playInAppBrowser(
        index: index,
        item: item,
        pageUrl: page,
        title: detail.title.isNotEmpty ? detail.title : item.title,
        live: false,
        detail: detail,
      );
      return;
    }

    final cap = _effectiveQualityCap;
    final candidates = PlaybackHelpers.streamCandidates(detail, cap);
    if (candidates.isEmpty) {
      _webviewFallbackStreak++;
      final page = detail.browserPlaybackUrl?.trim().isNotEmpty == true
          ? detail.browserPlaybackUrl!.trim()
          : item.url;
      await _playInAppBrowser(
        index: index,
        item: item,
        pageUrl: page,
        title: detail.title.isNotEmpty ? detail.title : item.title,
        live: false,
        detail: detail,
      );
      return;
    }

    _currentDetail = detail;

    VideoPlayerController? player;
    StreamQuality? stream;
    // 激进预加载接洽：该条目首候选流若已有预热好的解码器（整条"详情→选流
    // →解码器初始化"链已在首页空闲时完成），直接收编跳过 initialize；条目
    // 或流不匹配则 take() 返回 null，走原有冷启动路径，互不影响。
    if (candidates.isNotEmpty) {
      final adopted = MediaPrewarm.instance.take(
        item.url,
        candidates.first.url,
      );
      if (adopted != null) {
        if (adopted.value.isInitialized) {
          player = adopted;
          stream = candidates.first;
        } else {
          await adopted.dispose().catchError((_) {});
        }
      }
    }
    // 防级联：上一条刚掉进 WebView 兜底（多半是瞬时网络/CDN 抖动）时，
    // 下一条若用同样的 14s/2 候选预算大概率也超时 → 连续跳网页（用户感知
    // 为"播着播着全变网页，退出重进才恢复"）。此时把原生重试预算放大
    // （22s / 3 候选），只在更大预算下仍失败才降级 WebView。
    final nativeRetryBoost = _webviewFallbackStreak >= 1;
    final playerDeadline = DateTime.now().add(
      nativeRetryBoost
          ? const Duration(seconds: 22)
          : const Duration(seconds: 14),
    );
    final maxCandidates = nativeRetryBoost ? 3 : 2;
    // Try at most the top-2 candidates. The first is preferred (sorted by
    // quality); the second is a safety net for either (a) the first stream
    // returned a preview/teaser clip, or (b) init transiently failed. Going
    // beyond 2 wastes up to 8s per attempt before the user gives up.
    for (
      var i = 0;
      i < candidates.length && i < maxCandidates && player == null;
      i++
    ) {
      final c = candidates[i];
      if (seq != _loadSeq || !_canRun) {
        return;
      }
      final next = _createNetworkPlayer(c, detail.url);
      try {
        final remaining = playerDeadline.difference(DateTime.now());
        if (remaining.inMilliseconds <= 0) {
          _initializingControllers.remove(next);
          await next.dispose();
          break;
        }
        await next.initialize().timeout(
          remaining < const Duration(seconds: 8)
              ? remaining
              : const Duration(seconds: 8),
        );
        _initializingControllers.remove(next);
        if (PlaybackHelpers.isLikelyPreview(
          next,
          detail,
          siteId: widget.site?.id,
          isLive: widget.site?.kind == SiteKind.live,
        )) {
          await next.dispose();
          continue;
        }
        player = next;
        stream = c;
        break;
      } catch (_) {
        _initializingControllers.remove(next);
        try {
          await next.dispose();
        } catch (_) {}
      }
    }
    if (player == null || stream == null) {
      // Stream URLs failed → fall back to in-app WebView of the detail page.
      if (mounted && seq == _loadSeq) {
        _webviewFallbackStreak++;
        final page = detail.browserPlaybackUrl?.trim().isNotEmpty == true
            ? detail.browserPlaybackUrl!.trim()
            : (detail.url.startsWith('http') ? detail.url : item.url);
        await _playInAppBrowser(
          index: index,
          item: item,
          pageUrl: page,
          title: detail.title.isNotEmpty ? detail.title : item.title,
          live: false,
          detail: detail,
        );
        return;
      }
      return;
    }
    if (seq != _loadSeq || !_canRun) {
      await player.dispose();
      return;
    }
    // 原生播放成功：级联计数清零。
    _webviewFallbackStreak = 0;

    if (!mounted) {
      await player.dispose();
      return;
    }
    _currentStreamHeight = stream.height;
    _stallTicks = 0;
    // A quality already pinned by auto-lower must not be re-armed: reset the
    // per-item flag only when no cap is in effect, otherwise every stall would
    // cascade one rung lower (each replay re-arming the same item).
    if (_sessionQualityCap == null) _stallLoweredForItem = false;
    _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 4000;
    _muted = settings.muted;
    unawaited(player.setVolume(_muted ? 0 : 1).catchError((_) {}));
    _baseSpeed = PlaybackHelpers.estimateBaseSpeed(stream.height);

    if (seq != _loadSeq || !_canRun) {
      await player.dispose();
      return;
    }
    final ready = player;
    _controller = ready;
    // Fresh decoder: it honestly starts at 0:00, so drop the playhead filters'
    // memory of the previous one (see [_resetPlayheadTracking]).
    _resetPlayheadTracking();
    final effDur = PlaybackHelpers.effectiveDuration(
      ready,
      fallbackSec: detail.durationSec,
    );
    setState(() {
      _pageLoading = false;
      _titleText = detail.title;
      _totalTime.value = PlaybackHelpers.fmtDuration(effDur);
    });
    if (resume != null) {
      // Quality switch mid-video: restore the old position and PIN the bar
      // there. skip-intro must not fire — it would yank a mid-scene viewer
      // back to the intro end — and the bar must not fall back to the platform
      // reading either, which is the glitch this fix is about.
      _pinPlayhead(resume, effDur);
      try {
        await ready.seekTo(resume).timeout(const Duration(seconds: 4));
        if (!mounted || !identical(ready, _controller)) return;
      } catch (_) {}
    } else {
      _sliderValue.value = 0;
      _currentTime.value = '0:00';
      unawaited(
        PlaybackHelpers.skipIntroFromSettings(
          player,
          settings,
          fallbackDurationSec: detail.durationSec,
        ),
      );
    }
    PlaybackSolo.enforceSolo(ready);
    await ready.play();
    if (seq != _loadSeq || !_canRun) {
      if (identical(_controller, ready)) _controller = null;
      // A newer play may have already frozen this controller into the frozen
      // slot while we awaited play(); disposing it here would poison that
      // slot with a dead controller. Only dispose when we still own it.
      if (!identical(_frozenController, ready)) {
        try {
          await ready.pause();
        } catch (_) {}
        try {
          await ready.dispose();
        } catch (_) {}
      }
      return;
    }
    if (resume != null) {
      unawaited(_confirmResume(ready, resume));
    }
    // The preload wave launched by _restartPreloading() above already covers
    // index+1..+3; scheduling the same slots again here would race it and leak
    // a second initialized controller per swipe.
    _consecutiveFailures = 0;
    _recordWatch(item);
    _startProgressTimer();
    WakelockPlus.enable();
    _translateTitleOnly(detail.title);
    if (mounted) setState(() {});

    CacheManager.onVideoPlayed();
    _prunePageState(index);
  }

  /// Play a site page inside App WKWebView (Stripchat-style), not system Safari.
  ///
  /// Takes its own new seq: bumping [_loadSeq] here aborts any in-flight
  /// preload/play task, so a seq captured by the caller is already stale by
  /// the time we run — comparing against it would abort this method itself
  /// (the bug that made WebView playback dead).
  Future<void> _playInAppBrowser({
    required int index,
    required VideoItem item,
    required String pageUrl,
    required String title,
    required bool live,
    VideoDetail? detail,
    bool stripchat = false,
  }) async {
    _loadSeq++;
    final mySeq = _loadSeq;
    _disposePreload();
    // 与 search_feed_screen._playInAppBrowser 同款：统一收集当前/冻结/
    // 初始化中的解码器，静音压停后释放——早退路径也必然被覆盖，不会
    // 留下"页面下方一个还在出声的解码器"。
    final players = <VideoPlayerController>[
      if (_controller != null) _controller!,
      if (_frozenController != null) _frozenController!,
      ..._initializingControllers,
    ];
    _controller = null;
    _frozenController = null;
    _frozenIndex = null;
    _initializingControllers.clear();
    for (final p in players.toSet()) {
      unawaited(_mutePauseDispose(p));
    }
    await _disposeController();
    if (mySeq != _loadSeq || !_canRun || !mounted) {
      WakelockPlus.disable();
      return;
    }
    final url = pageUrl.trim();
    if (!url.startsWith('http')) {
      setState(() {
        _pageLoading = false;
        _browserLiveUrl = null;
        _browserIsStripchat = false;
        _livePaused = false;
      });
      PlaybackHelpers.toast(context, '无法打开页面地址');
      WakelockPlus.disable();
      return;
    }
    _currentIndex = index;
    _currentDetail = detail;
    _browserLiveUrl = url;
    _livePaused = false;
    // Both providers can restore a promotional/full-site shell after an iOS
    // background round-trip. Keep their WebViews in controlled player mode.
    final focusLive =
        live &&
        (widget.site?.isChaturbate == true || widget.site?.isStripchat == true);
    _browserIsStripchat = focusLive;
    _titleText = title;
    _totalTime.value = live ? 'LIVE' : '-';
    _speedLabel.value = live ? '' : '网页';
    // No native decoder owns the progress bar here.
    _resetPlayheadTracking();
    _sliderValue.value = 0;
    _currentTime.value = live ? 'LIVE' : '0:00';
    setState(() => _pageLoading = false);
    WakelockPlus.enable();
    if (live || stripchat) {
      _startLiveWatchdog();
    } else {
      _liveWatchdog?.cancel();
      _liveWatchdog = null;
    }
  }

  Future<void> _toggleBrowserLivePlayback() async {
    if (_browserLiveUrl == null) return;
    try {
      if (_livePaused) {
        await StripchatLiveView.resumeLive();
        if (!_canRun || _browserLiveUrl == null) return;
        _watchSession.resumed(
          _items[_currentIndex],
          siteId: _siteId,
          title: _currentDetail?.title,
        );
        setState(() => _livePaused = false);
        // 复播后重新点亮屏幕常亮（暂停时已释放），与控制器播放路径一致。
        WakelockPlus.enable();
      } else {
        await StripchatLiveView.pauseLive();
        if (mounted) setState(() => _livePaused = true);
        // 用户主动暂停：释放屏幕常亮，否则WebView暂停后屏幕不熄灭。
        WakelockPlus.disable();
      }
    } catch (_) {}
  }

  /// Soft-recover stalled Stripchat/WebView live without full page reload.
  void _startLiveWatchdog() {
    _liveWatchdog?.cancel();
    _liveWatchdog = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!_canRun || _browserLiveUrl == null) {
        _liveWatchdog?.cancel();
        _liveWatchdog = null;
        return;
      }
      if (!_appInForeground) return;
      unawaited(StripchatLiveView.kickPlayback());
    });
  }

  /// 直播自动切下一个直播间（原生跳过按钮 / 连接超时 6 秒 / 失败信号共用）：
  /// 动画滑到下一页，让真实的 _onPageChanged 触发与手动往下滑完全一致的
  /// 清理链路——旧 WebView 平台视图随房间 URL 换 key 销毁、预载槽与冻结
  /// 控制器回收、看门狗重置，内存不残留。末页回绕时 PageView 无法向后
  /// 动画，直接播放首条并重钉控制器。
  void _autoAdvanceLive() {
    if (!mounted || !_canRun || _browserLiveUrl == null) return;
    if (_items.length < 2) return;
    if (_autoAdvancingLive) return;
    _autoAdvancingLive = true;
    final current = _pageCtrl.hasClients
        ? (_pageCtrl.page?.round() ?? _currentIndex)
        : _currentIndex;
    final next = current + 1;
    Future<void> done;
    if (next < _items.length && _pageCtrl.hasClients) {
      done = _pageCtrl.animateToPage(
        next,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    } else {
      done = _playIndex(0);
      _schedulePageResync();
    }
    unawaited(
      done.catchError((_) {}).whenComplete(() {
        _autoAdvancingLive = false;
      }),
    );
  }

  /// A standalone history entry has no next room. Keep Back available and
  /// report the failure rather than switching to an unrelated feed.
  void _onNativeLiveFailed(String message) {
    if (!mounted || !_canRun || _browserLiveUrl == null) return;
    debugPrint('ePickle live auto-skip: $message');
    if (_items.length < 2) {
      PlaybackHelpers.toast(context, message);
      return;
    }
    _autoAdvanceLive();
  }

  /// Drop items far from the play head so memory stays bounded.
  void _trimItemsWindow() {
    if (_items.length <= _maxLiveItems) return;
    final i = _currentIndex.clamp(0, _items.length - 1);
    final half = _maxLiveItems ~/ 2;
    var start = (i - half).clamp(0, _items.length);
    var end = (start + _maxLiveItems).clamp(0, _items.length);
    if (end - start < _maxLiveItems) {
      start = (end - _maxLiveItems).clamp(0, end);
    }
    if (start == 0 && end == _items.length) return;
    final kept = _items.sublist(start, end);
    _items
      ..clear()
      ..addAll(kept);
    _currentIndex = (i - start).clamp(0, _items.length - 1);
    _seen
      ..clear()
      ..addAll(kept.map((e) => e.viewkey));
    // Rebase detail cache keys to new indices (drop far entries).
    final rebased = <int, VideoDetail>{};
    for (final e in _detailCache.entries) {
      final ni = e.key - start;
      if (ni >= 0 && ni < _items.length) rebased[ni] = e.value;
    }
    _detailCache
      ..clear()
      ..addAll(rebased);
    // In-flight fetches are keyed by the OLD indices; the URL guard inside
    // _detailFor keeps them from committing to the wrong item, but drop the
    // handles so awaiters are not re-sharing a stale entry.
    _inflightDetails.clear();
    // Rebased indices invalidate frozen/preload slots keyed by old indices:
    // a stale alias could replay a trimmed-away item's stream under a new
    // item's title. Drop all slots; they re-arm on the next play/preload wave.
    final stalePlayers = <VideoPlayerController>[
      if (_frozenController != null) _frozenController!,
    ];
    _frozenController = null;
    _frozenIndex = null;
    _frozenStreamHeight = 0;
    for (final slot in _preloadSlots) {
      _disposePreloadSlot(slot);
    }
    for (final p in stalePlayers) {
      unawaited(_mutePauseDispose(p));
    }
    if (_pageCtrl.hasClients) {
      try {
        _pageCtrl.jumpToPage(_currentIndex);
      } catch (_) {}
    }
    // Indices just rebased, so invalidate any in-flight _playIndex that
    // captured a pre-trim index: it would otherwise commit _detailCache[...]
    // / _items[...] for a DIFFERENT video. Bumping the seq makes it abort at
    // its next `seq != _loadSeq` guard and re-arm against the rebased list.
    _loadSeq++;
    // 700ms 自动跳过计划同样捕获了旧索引：作废它（_scheduleSkipToNext
    // 的 epoch 守卫在回调里放行前检查）。
    _itemsEpoch++;
    // 预加载槽刚被清空且 _loadSeq 已变：立刻重启预加载波次，否则要等
    // 下一次 onPageChanged 才补上，触发裁剪的那批滑动里下一条没有预缓冲
    // （search_feed_screen 的同款重基逻辑即如此）。自带守卫：后台/停播时
    // 直接返回；_preloadCycle(旧值)!=_loadSeq 保证必然执行。
    _restartPreloading();
  }

  Future<void> _disposeController() async {
    _progressTimer?.cancel();
    _progressTimer = null;
    final c = _controller;
    if (c == null) return;
    // Detach only if field still points here (avoid racing a newer play).
    if (identical(_controller, c)) {
      _controller = null;
    }
    // Always dispose the detached handle — never skip by seqGuard (leak).
    try {
      await c.pause();
    } catch (_) {}
    try {
      await c.dispose();
    } catch (_) {}
  }

  void _startProgressTimer() {
    final ctrl = _controller;
    if (ctrl == null || !_canRun) return;
    _progressTimer?.cancel();
    _lastBufferedMs = 0;
    _lastTickMs = 0;
    _lastPosMs = 0;
    _smoothedSpeedKbps = 0;
    _speedSamples = 0;
    // 200ms feels smoother than 400ms; skip UI while user is dragging.
    _progressTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!_canRun ||
          !identical(ctrl, _controller) ||
          !ctrl.value.isInitialized) {
        _progressTimer?.cancel();
        _progressTimer = null;
        return;
      }
      // Skip update while seeking, but keep timer alive
      if (_seeking) return;

      final dur = PlaybackHelpers.effectiveDuration(
        ctrl,
        fallbackSec: _currentDetail?.durationSec ?? 0,
      );
      if (dur.inMilliseconds <= 0) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final pinned = _seekPin != null && now < _seekPinUntilMs;
      // 平台读到的 position 不一定是真播放头（iOS seek 换段期间 AVPlayer 报
      // "时间未知"，avfoundation 层把它溢出成 ~1ms；见 PlaybackHelpers.playhead）。
      // seek 未落定时钉在用户目标上，其余时候沿用最后一次可信位置——绝不把这
      // 种假 0 画进进度条（"进度条回到原点 / 像重新载入"）。
      final raw = ctrl.value.position;
      final trusted = PlaybackHelpers.playhead(
        raw,
        duration: dur,
        lastGood: _lastGoodPos,
        pendingSeek: pinned ? _seekPin : null,
      );
      Duration? shown = trusted;
      if (trusted == null) {
        if (pinned) {
          shown = _seekPin;
        } else {
          _seekPin = null;
          _glitchTicks++;
          if (_glitchTicks >= _glitchTicksToTrust) {
            // 连续多次都不可信：不是抖动，播放器真的回到了这个位置。
            _lastGoodPos = null;
            _glitchTicks = 0;
            shown = PlaybackHelpers.playhead(raw, duration: dur);
          }
        }
      } else {
        _glitchTicks = 0;
        final pin = _seekPin;
        if (pin != null &&
            PlaybackHelpers.gap(trusted, pin) <=
                PlaybackHelpers.seekTolerance) {
          _seekPin = null; // 播放器已跟上这次 seek，解除钉住
        }
      }
      final ranges = ctrl.value.buffered;
      final bufMs = ranges.isEmpty
          ? 0.0
          : ranges.last.end.inMilliseconds.toDouble();
      if (trusted != null) {
        final posMs = trusted.inMilliseconds.toDouble();
        if (_lastTickMs > 0) {
          final dMs = now - _lastTickMs;
          final dBuf = bufMs - _lastBufferedMs;
          final dPlayed = posMs - _lastPosMs;
          final downloaded = (dBuf + dPlayed).clamp(0.0, double.infinity);
          if (dMs > 0 && downloaded > 0) {
            final ratio = (downloaded / dMs).clamp(0.0, 3.0);
            final sample = (_baseSpeed * ratio).clamp(0, 12000).toDouble();
            // Warm up and use a slower rise so one buffer burst cannot jump the label.
            _speedSamples++;
            if (_speedSamples >= 3) {
              if (_smoothedSpeedKbps <= 0) {
                _smoothedSpeedKbps = sample.clamp(0, 1200);
              } else {
                final weight = sample > _smoothedSpeedKbps ? 0.08 : 0.24;
                _smoothedSpeedKbps += (sample - _smoothedSpeedKbps) * weight;
              }
            }
            if (_speedSamples >= 3) {
              final speed = _smoothedSpeedKbps.round().clamp(0, 20000);
              final label = '$speed Kbps';
              if (label != _lastSpeedLabel) {
                _lastSpeedLabel = label;
                _speedLabel.value = label;
              }
            }
          }
          // Stall: playing but position barely advances.
          final isPlaying = ctrl.value.isPlaying;
          final nearEnd = posMs >= dur.inMilliseconds - 800;
          final armed = now >= _stallArmedAfterMs;
          if (armed &&
              isPlaying &&
              !nearEnd &&
              dMs >= 150 &&
              dPlayed < 40 &&
              posMs > 2000) {
            _stallTicks++;
          } else if (dPlayed >= 80) {
            _stallTicks = 0;
          }
          if (_stallTicks >= 14) {
            _stallTicks = 0;
            // ignore: unawaited_futures
            _maybeAutoLowerQuality();
          }
        }
        _lastBufferedMs = bufMs;
        _lastTickMs = now;
        _lastPosMs = posMs;
      } else {
        // 位置不可信：速度与卡顿都需要真实位移，重新起算基线，别把垃圾喂进去
        // （否则一次假 0 会被算成"播放中位置不走"，直接触发自动降档）。
        _lastTickMs = 0;
        _lastBufferedMs = 0;
      }
      if (shown == null) return;
      _lastGoodPos = shown;
      _sliderValue.value = (shown.inMilliseconds / dur.inMilliseconds).clamp(
        0.0,
        1.0,
      );
      _currentTime.value = PlaybackHelpers.fmtDuration(shown);
      final t = PlaybackHelpers.fmtDuration(dur);
      if (t != _totalTime.value) {
        _totalTime.value = t;
      }
    });
  }

  void _onPageChanged(int page) {
    if (_resyncingPage) return;
    if (page == _currentIndex) return;
    _watchSession.leaving();
    if (_browserLiveUrl != null) {
      _liveWatchdog?.cancel();
      _liveWatchdog = null;
      // Leaving a browser-live page: pause the old WebView immediately or it
      // keeps streaming audio until a later rebuild.
      unawaited(StripchatLiveView.pauseLive().catchError((_) {}));
      _browserLiveUrl = null;
      _browserIsStripchat = false;
      _livePaused = false;
    }
    // Stall auto-lower is per-item only.
    _sessionQualityCap = null;
    _stallLoweredForItem = false;
    _stallTicks = 0;
    _prunePageState(page);
    // Hard switch: dispose old, play new only
    _playIndex(page);
    if (page >= _items.length - 3) {
      _loadMore();
    }
  }

  Future<void> _translateTitleOnly(String title) async {
    if (title.isEmpty) return;
    if (widget.site?.kind == SiteKind.live) return;
    // 翻译是一次网络往返，期间用户可能已滑到下一条：记住本次播放的 seq，
    // 返回时已换片就不再把旧标题的译文盖到新片的标题栏上。
    final seq = _loadSeq;
    // Already Chinese (e.g. 中 tab) — keep as-is.
    if (!Translator.needsTranslation(title)) {
      if (mounted && seq == _loadSeq) setState(() => _titleText = title);
      return;
    }
    try {
      final zh = await context.read<Translator>().enToZh(title);
      if (!mounted || zh.isEmpty || seq != _loadSeq) return;
      setState(() => _titleText = zh);
      // Also update list item so next swipe shows Chinese immediately.
      final i = _currentIndex;
      if (i >= 0 && i < _items.length) {
        final item = _items[i];
        if (item.title == title) _items[i] = item.copyWith(title: zh);
        unawaited(
          context.read<WatchHistory>().translateTitle(
            SavedVideo.keyFor(item, _siteId),
            title,
            zh,
          ),
        );
      }
    } catch (_) {}
  }

  /// Batch-translate newly loaded English titles; prioritize near current index.
  Future<void> _translateItemsRange(int start) async {
    if (start < 0 || start >= _items.length) return;
    if (widget.kind == VideoFeedKind.zhong ||
        widget.site?.kind == SiteKind.live) {
      return;
    }
    try {
      final slice = _items.sublist(start);
      final urls = slice.map((e) => e.url).toList();
      final titles = slice.map((e) => e.title).toList();
      // Translate current neighborhood first (snappier UI), then the rest.
      final order = List<int>.generate(titles.length, (i) => i);
      order.sort((a, b) {
        final da = ((start + a) - _currentIndex).abs();
        final db = ((start + b) - _currentIndex).abs();
        return da.compareTo(db);
      });
      final orderedTitles = [for (final i in order) titles[i]];
      final zhOrdered = await context.read<Translator>().batchEnToZh(
        orderedTitles,
        isCurrent: () => mounted,
      );
      if (!mounted) return;
      final zh = List<String>.filled(titles.length, '');
      for (var k = 0; k < order.length; k++) {
        zh[order[k]] = zhOrdered[k];
      }
      setState(() {
        for (var i = 0; i < zh.length; i++) {
          final idx = start + i;
          if (idx >= _items.length) break;
          if (_items[idx].url != urls[i]) continue;
          if (zh[i].isEmpty || zh[i] == titles[i]) continue;
          _items[idx] = _items[idx].copyWith(title: zh[i]);
          if (idx == _currentIndex &&
              (_titleText == titles[i] || _titleText.isEmpty)) {
            _titleText = zh[i];
          }
        }
      });
    } catch (_) {}
  }

  /// Forget every playhead the previous decoder taught us. Called whenever a
  /// controller is (re)attached: a fresh player starts at 0:00, and carrying
  /// the old memory over would make the glitch filter reject its honest reads.
  void _resetPlayheadTracking() {
    _lastGoodPos = null;
    _seekPin = null;
    _seekPinUntilMs = 0;
    _glitchTicks = 0;
  }

  /// Put the progress UI on [target] and hold it there until the player
  /// confirms the seek, or [_seekPinWindowMs] expires
  /// (see [PlaybackHelpers.playhead]).
  ///
  /// [total] only redraws the ratio; pass null to keep the ratio the bar is
  /// already showing (a reload in flight has no new duration yet).
  void _pinPlayhead(Duration target, [Duration? total]) {
    _seekPin = target;
    _seekPinUntilMs = DateTime.now().millisecondsSinceEpoch + _seekPinWindowMs;
    _lastGoodPos = target;
    _glitchTicks = 0;
    final t = total;
    if (t == null) return;
    if (t.inMilliseconds > 0) {
      _sliderValue.value = (target.inMilliseconds / t.inMilliseconds).clamp(
        0.0,
        1.0,
      );
    }
    _currentTime.value = PlaybackHelpers.fmtDuration(target);
  }

  /// Playhead a quality switch / auto-lower must resume from: the pending seek
  /// target, else the last believable position. Never read the raw platform
  /// value here — an "unknown position" reading (≈0) is exactly what restarted
  /// the reloaded video from 0:00.
  Duration? get _resumePoint {
    final pin = _seekPin;
    if (pin != null && pin > Duration.zero) return pin;
    final good = _lastGoodPos;
    if (good != null && good > Duration.zero) return good;
    return null;
  }

  /// Confirm a resume seek once the plugin's 100 ms position poll had a chance
  /// to report the platform's own value (right after `seekTo` the plugin writes
  /// the requested position into `value` optimistically, so checking any sooner
  /// proves nothing). A just-initialized HLS player can swallow that first seek
  /// while it is still filling its initial buffer — the plugin resolves the call
  /// anyway — which is how a quality switch ended up replaying from 0:00.
  Future<void> _confirmResume(
    VideoPlayerController ctrl,
    Duration target,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted || !identical(ctrl, _controller)) return;
    final dur = ctrl.value.duration;
    if (dur.inMilliseconds <= 0) return;
    final ok = PlaybackHelpers.playhead(
      ctrl.value.position,
      duration: dur,
      pendingSeek: target,
    );
    if (ok != null) return;
    try {
      await ctrl.seekTo(target).timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  /// Drag/tap preview only — never touch the player (prevents snap-back).
  void _onSeekPreview(double v) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final durMs = c.value.duration.inMilliseconds;
    if (durMs <= 0) return;
    final pos = (durMs * v).round();
    _sliderValue.value = v.clamp(0.0, 1.0);
    _currentTime.value = PlaybackHelpers.fmtDuration(
      Duration(milliseconds: pos),
    );
  }

  /// Seek after drag/tap ends; keep [_seeking] until the player position settles.
  Future<void> _onSeekCommit(double v) async {
    // Buffer refill after seek is normal — not a stall.
    _stallTicks = 0;
    _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 3000;
    final c = _controller;
    if (c == null || !c.value.isInitialized) {
      _seeking = false;
      return;
    }
    final durMs = c.value.duration.inMilliseconds;
    if (durMs <= 0) {
      _seeking = false;
      return;
    }
    final target = v.clamp(0.0, 1.0);
    final posMs = (durMs * target).round();
    _seeking = true;
    // Pin the bar to the requested target. The player's own position cannot be
    // used to paint progress right after a seek: iOS reports an unknown time
    // (≈0) until the seeked-to segment is decoded, so the bar used to snap back
    // to 0:00 — and the progress timer's next readable tick releases the pin.
    _pinPlayhead(Duration(milliseconds: posMs), Duration(milliseconds: durMs));
    try {
      // Timeout a hanging seek so _seeking can never wedge the progress bar.
      await c
          .seekTo(Duration(milliseconds: posMs))
          .timeout(const Duration(seconds: 4));
      // Brief hold so the progress timer doesn't read a stale position.
      await Future<void>.delayed(const Duration(milliseconds: 120));
    } catch (_) {
    } finally {
      if (mounted) _seeking = false;
    }
  }

  void _toggleMute() {
    _muted = !_muted;
    _controller?.setVolume(_muted ? 0 : 1);
    if (_browserLiveUrl != null) {
      unawaited(StripchatLiveView.setMuted(_muted).catchError((_) {}));
    }
    context.read<AppSettings>().setMuted(_muted);
    setState(() {});
  }

  Future<void> _fastForward() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final duration = c.value.duration;
    // 快进基准必须是可信播放头：seek 换段期间平台会报 ~0，用它算 +45s 会把
    // 正在中段看的视频原地拉回开头附近。
    final currentPos =
        PlaybackHelpers.playhead(
          c.value.position,
          duration: duration,
          lastGood: _lastGoodPos,
        ) ??
        _lastGoodPos;
    if (currentPos == null) return;
    final newPos = currentPos + const Duration(seconds: 45);
    final target = newPos < duration ? newPos : duration;
    _pinPlayhead(target, duration);

    _seeking = true;
    void settle() {
      Future.delayed(const Duration(milliseconds: 120), () {
        if (mounted) _seeking = false;
      });
    }

    try {
      await c.seekTo(target).timeout(const Duration(seconds: 4));
      settle();
    } catch (_) {
      // Controller swapped / disposed mid-seek: never leave _seeking stuck.
      if (mounted) _seeking = false;
    }
  }

  Future<void> _maybeAutoLowerQuality() async {
    if (!mounted || _stallLowering || _stallLoweredForItem) return;
    final enabled =
        _settings?.autoLowerOnStall ??
        context.read<AppSettings>().autoLowerOnStall;
    if (!enabled) return;
    final detail = _currentDetail;
    if (detail == null || detail.streams.length < 2) return;
    final heights = detail.streams
        .map((s) => s.height)
        .where((h) => h > 0)
        .toSet();
    if (heights.length < 2) return; // single fake stream (e.g. 中源) — skip
    final curH = _currentStreamHeight;
    if (curH <= 0) return;
    final lower =
        detail.streams.where((s) => s.height > 0 && s.height < curH).toList()
          ..sort((a, b) => b.height.compareTo(a.height));
    if (lower.isEmpty) return;

    final target = lower.first;
    _stallLowering = true;
    _stallLoweredForItem = true;
    _sessionQualityCap = target.height;
    // Resume from the current position — a mid-scene auto quality drop must
    // not restart the video from 0:00. Sampled through [_resumePoint]: a raw
    // platform read right after a seek can be the "unknown position" ≈0, which
    // is the other half of "自动降档后从 0:00 重播".
    final resume = _resumePoint;
    try {
      if (mounted) {
        PlaybackHelpers.toast(
          context,
          '卡顿，已自动降至 ${target.label}（仅本条）',
          duration: const Duration(seconds: 2),
        );
      }
      if (mounted) await _playIndex(_currentIndex, resumeFrom: resume);
    } finally {
      _stallLowering = false;
    }
  }

  void _openPlayerSettings() {
    final detail = _currentDetail;
    final heights = <int>[];
    if (detail != null) {
      for (final s in detail.streams) {
        if (s.height > 0) heights.add(s.height);
      }
    }
    showPlayerSettingsSheet(
      context,
      player: this,
      qualityHeights: heights.isEmpty ? null : heights,
      onFastForward: _fastForward,
      onQualityChanged: () {
        _sessionQualityCap = null;
        // Keep the playhead: a manual quality switch restarts from 0:00
        // otherwise (same filtered source as the auto-lower path).
        final resume = _resumePoint;
        if (mounted) _playIndex(_currentIndex, resumeFrom: resume);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_items.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _error ?? '内容不存在(404)',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                  ),
                  onPressed: () {
                    setState(() {
                      _loading = true;
                      _error = null;
                    });
                    _active = true;
                    _loadMore();
                  },
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final immersive = context.select<PlayerChrome, bool>((c) => c.immersive);

    final chrome = context.read<PlayerChrome>();
    return PopScope(
      canPop: _allowPop || defaultTargetPlatform == TargetPlatform.iOS,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          // 页面此刻正在退出、context 仍有效：取消在途的列表/详情请求
          // （退后台路径的 _cancelBackgroundWork 已做，退出路径此前没有）。
          context.read<PhubApi>().cancelRequests('feed disposed');
          context.read<XvideosApi>().cancelRequests('feed disposed');
          context.read<MitaoApi>().cancelRequests('feed disposed');
          context.read<HuangGuoApi>().cancelRequests('feed disposed');
          context.read<GenericSiteApi>().cancelRequests('feed disposed');
          stopPlaybackImmediately();
          return;
        }
        if (immersive) {
          // ignore: unawaited_futures
          chrome
              .exitFullscreen()
              .then((_) {
                _autoRotate?.syncLandscapeMode(false, fromUser: true);
                if (mounted) {
                  setState(() {});
                  _schedulePageResync();
                }
              })
              .catchError((_) {});
          return;
        }
        // ignore: unawaited_futures
        _exitAfterStopping();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: chrome.wrapBody(
          context,
          GestureDetector(
            onTap: () {
              if (_browserLiveUrl != null) {
                unawaited(_toggleBrowserLivePlayback());
                return;
              }
              final c = _controller;
              if (c == null || !c.value.isInitialized) return;
              if (c.value.isPlaying) {
                unawaited(c.pause().catchError((_) {}));
              } else {
                PlaybackSolo.enforceSolo(c);
                unawaited(c.play().catchError((_) {}));
              }
            },
            onLongPressStart: (_) => unawaited(
              _controller?.setPlaybackSpeed(3.0).catchError((_) {}),
            ),
            onLongPressEnd: (_) => unawaited(
              _controller?.setPlaybackSpeed(1.0).catchError((_) {}),
            ),
            onLongPressCancel: () => unawaited(
              _controller?.setPlaybackSpeed(1.0).catchError((_) {}),
            ),
            child: VideoPlayerPage(
              items: _items,
              currentIndex: _currentIndex,
              controller: _controller,
              pageLoading: _pageLoading,
              muted: _muted,
              immersive: immersive,
              pageCtrl: _pageCtrl,
              sliderValue: _sliderValue,
              currentTime: _currentTime,
              totalTime: _totalTime,
              titleText: _titleText,
              speedLabel: _speedLabel,
              siteId: _siteId,
              onLiveFailure: _onNativeLiveFailed,
              onBrowserPlaying: () {
                if (_browserLiveUrl != null && _items.isNotEmpty) {
                  _recordWatch(_items[_currentIndex]);
                }
              },
              browserLiveUrl: _browserLiveUrl,
              browserIsStripchat:
                  widget.site?.isStripchat == true || _browserIsStripchat,
              isLive: widget.site?.kind == SiteKind.live,
              livePaused: _livePaused,
              onPageChanged: _onPageChanged,
              onMute: _toggleMute,
              onFastForward: _fastForward,
              onFullscreen: _toggleFullscreen,
              onBack: _exitAfterStopping,
              onOpenSettings: _openPlayerSettings,
              onLiveToggle: () => unawaited(_toggleBrowserLivePlayback()),
              onSeekPreview: _onSeekPreview,
              onSeekStart: () => _seeking = true,
              onSeekEnd: _onSeekCommit,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _freezePrevious(
    VideoPlayerController controller,
    int index,
    int streamHeight,
  ) async {
    // 并发 _playIndex 竞态护栏：冻结过程中的多次 await 之间若又启动了新
    // 一轮播放（_loadSeq 已变），本轮的迟到写回会覆盖新播放刚停进冻结槽
    // 的控制器。入口记下 seq，末尾复核——过期则本控制器已是孤儿，静默
    // 释放、不碰冻结槽（与下方 !_canRun 分支同型）。
    final seq = _loadSeq;
    final stale = _frozenController;
    _frozenController = null;
    _frozenIndex = null;
    if (stale != null && !identical(stale, controller)) {
      try {
        await stale.pause();
      } catch (_) {}
      try {
        await stale.dispose();
      } catch (_) {}
    }
    // 还原速度/静音/暂停必须逐项独立兜底：合并成一个 try 时，任一调用抛
    // （平台异常被吞），pause 就被跳过，一个仍在出声的控制器被停进冻结槽
    // ——正是"当前视频在播、后台还有一个视频在响"的僵尸来源。
    try {
      // 长按 3 倍速期间被冻结的控制器，回看时会以 3x 重放 —— 冻结时一并还原。
      await controller.setPlaybackSpeed(1.0);
    } catch (_) {}
    try {
      await controller.setVolume(0);
    } catch (_) {}
    try {
      await controller.pause();
    } catch (_) {}
    if (!_canRun) {
      try {
        await controller.dispose();
      } catch (_) {}
      return;
    }
    if (seq != _loadSeq) {
      try {
        await controller.dispose();
      } catch (_) {}
      return;
    }
    _frozenController = controller;
    _frozenIndex = index;
    _frozenStreamHeight = streamHeight;
  }

  void _prunePageState(int currentIndex) {
    final lastFuturePage = currentIndex + _preloadSlotCount + 1;
    _detailCache.removeWhere(
      (index, _) => index < currentIndex - 1 || index > lastFuturePage,
    );
  }
}
