import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../widgets/playback_surface.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/video_item.dart';
import '../services/generic_site_api.dart';
import '../services/huangguo_api.dart';
import '../services/langmei_api.dart';
import '../services/mitao_api.dart';
import '../services/phub_api.dart';
import '../services/translator.dart';
import '../services/xvideos_api.dart';
import '../services/app_settings.dart';
import '../services/app_route_observer.dart';
import '../services/auto_rotate_controller.dart';
import '../services/media_prewarm.dart';
import '../services/feed_detail_cache.dart';
import '../services/player_chrome.dart';
import '../services/source_catalog.dart';
import '../services/watch_history.dart';
import '../utils/http_headers.dart';
import '../utils/playback_helpers.dart';
import '../widgets/forward_45_icon.dart';
import '../widgets/video_like_button.dart';
import '../widgets/player_settings_sheet.dart';
import '../widgets/stripchat_live_view.dart';

/// Which backend to use for detail / headers.
enum SearchSource {
  ph,
  x,
  zhong,
  huangguo,
  langmei,
  generic;

  static SearchSource forSite(SiteDef site) {
    if (site.isLangmeiParser) return langmei;
    return switch (site.parserId ?? site.id) {
      'pornhub' => ph,
      'xvideos' => x,
      'mitao' => zhong,
      'huangguo' => huangguo,
      _ => generic,
    };
  }
}

extension ShortDramaSource on SearchSource {
  /// 黄果是「整部剧卡片 → 选集连播」的短剧源。
  bool get isShortDrama => this == SearchSource.huangguo;
}

/// Vertical swipe player for search results.
/// Single active player + one silent pre-buffered next-video controller
/// (TikTok-style) for instant swipe; preloads next detail; can append pages via [onLoadMore].
class SearchFeedScreen extends StatefulWidget {
  const SearchFeedScreen({
    super.key,
    required this.items,
    required this.source,
    this.initialIndex = 0,
    this.title = '播放',
    this.onLoadMore,
    this.site,
  });

  final List<VideoItem> items;
  final SearchSource source;
  final int initialIndex;
  final String title;

  /// Returns newly appended items (may be empty when no more).
  final Future<List<VideoItem>> Function()? onLoadMore;

  /// Required when [source] is [SearchSource.generic].
  final SiteDef? site;

  @override
  State<SearchFeedScreen> createState() => _SearchFeedScreenState();
}

class _SearchFeedScreenState extends State<SearchFeedScreen>
    with WidgetsBindingObserver, RouteAware {
  late final WatchSession _watchSession;
  String? get _siteId =>
      widget.site?.id ??
      switch (widget.source) {
        SearchSource.ph => 'pornhub',
        SearchSource.x => 'xvideos',
        SearchSource.zhong => 'mitao',
        SearchSource.huangguo => 'huangguo',
        _ => null,
      };

  void _recordPlaying() {
    if (!_canRun ||
        widget.site?.kind == SiteKind.live ||
        _index < 0 ||
        _index >= _items.length) {
      return;
    }
    final item = _items[_index];
    _watchSession.started(
      item,
      siteId: _siteId,
      title: SavedVideo.hasChinese(_titleText)
          ? _titleText
          : _detailCache[_index]?.title,
    );
  }

  late final PageController _pageCtrl;
  late final List<VideoItem> _items;
  late int _index;
  int _seq = 0;

  /// 连续掉进 WebView 兜底的条目数（原生播放成功即清零）。≥1 时给下一条
  /// 更大的原生重试预算（22s/3 候选），打破"一条跳网页后条条跳网页"的
  /// 级联（瞬时网络抖动期间 14s/2 候选会条条超时）。
  int _webviewFallbackStreak = 0;

  VideoPlayerController? _controller;
  VideoPlayerController? _frozenController;
  int? _frozenIndex;
  int _frozenStreamHeight = 0;
  bool _pageLoading = false;
  bool _loadingMore = false;
  bool _muted = false;
  bool _seeking = false;

  /// 流提取失败的兜底播放页：非空时当前页改为应用内 WebView 渲染该 URL
  /// （与 video_feed_screen 的网页播放同款）。翻页/退出即清空。
  String? _browserPageUrl;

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

  String _titleText = '';
  // Notifiers: the progress timer fires up to 5x/second — only the small
  // label widgets may rebuild, never the whole player page.
  final ValueNotifier<String> _speedLabel = ValueNotifier<String>('');
  double _smoothedSpeedKbps = 0;
  int _speedSamples = 0;
  final ValueNotifier<String> _totalTime = ValueNotifier<String>('0:00');
  Timer? _progressTimer;
  Timer? _retryTimer;
  final ValueNotifier<double> _slider = ValueNotifier(0);
  final ValueNotifier<String> _curTime = ValueNotifier('0:00');

  final Map<int, VideoDetail> _detailCache = {};

  /// 已对哪些条目做过"浏览器兜底详情→原生流"的一次性重试。
  final Set<String> _browserOnlyRetried = {};

  /// 已展开成连续剧集的系列（key = 系列详情 url），防止重复插入。
  final Set<String> _expandedSeries = {};

  /// 列表结构版本：插入剧集条目后递增，使在途预取结果作废。
  int _itemsEpoch = 0;

  int _preloadWaveSeq = 0;
  int _preloadWaveIndex = -1;
  PlayerChrome? _chrome;
  AutoRotateController? _autoRotate;
  AppSettings? _settings;

  bool _showExitButton = false;
  Timer? _hideTimer;
  bool _speedBoostActive = false;
  bool _manualPaused = false;
  double? _dragStartX;
  Duration? _dragStartPosition;
  Duration? _dragTargetPosition;
  String _seekPreviewText = '';
  bool _resumePlaybackOnRouteReturn = false;

  /// 播放会话是否处于活跃期（startPlaying 置位，路由压栈/停止/压后台
  /// 复位）。前台 resumed 事件据此判断是否需要重新拉起播放——不在活跃期
  /// （例如用户已返回列表页）时，后台 resumed 不应自行起播。
  bool _active = true;
  PageRoute<dynamic>? _route;

  /// Shared iOS/Android lookahead pool (slot 0..preloadSlotCount-1).
  final List<PreloadSlot> _preloadSlots = [];

  int _currentStreamHeight = 0;
  int? _sessionQualityCap;
  int _stallTicks = 0;
  bool _stallLowering = false;
  bool _stallLoweredForItem = false;
  int _stallArmedAfterMs = 0;
  bool _resyncingPage = false;
  bool _appInForeground = true;
  bool _resumePlaybackOnForeground = false;
  bool _allowPop = false;
  bool _exiting = false;
  final Set<VideoPlayerController> _initializingControllers = {};

  late final Map<String, String> _headers = _buildHeaders();

  int get _effectiveQualityCap {
    if (_sessionQualityCap != null) return _sessionQualityCap!;
    return _settings?.qualityCap ?? 0;
  }

  /// Keep the decoder budget identical on iOS and Android.
  int get _preloadSlotCount => PlaybackHelpers.preloadSlotCount;

  /// How long a seek target is held in the progress UI before the player's own
  /// (possibly bogus) reading is believed again.
  static const _seekPinWindowMs = 6000;

  /// Rejected readings after which the platform reading wins.
  static const _glitchTicksToTrust = 8;

  bool get _multiPreload => _preloadSlotCount > 1;
  bool get _canRun => mounted && _appInForeground && _active;

  Map<String, String> _buildHeaders() {
    switch (widget.source) {
      case SearchSource.x:
        return AppHttpHeaders.forMediaUrl(
          null,
          pageUrl: 'https://www.xvideos.com',
        );
      case SearchSource.zhong:
        return {
          ...AppHttpHeaders.forMediaUrl(null, pageUrl: 'https://mitaohk.com'),
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        };
      case SearchSource.ph:
        return AppHttpHeaders.forMediaUrl(
          null,
          pageUrl: 'https://www.pornhub.com',
        );
      case SearchSource.huangguo:
        final s = widget.site;
        final base =
            (_settings?.huangguoDomain ??
                    s?.primaryHost ??
                    HuangGuoApi.defaultBase)
                .replaceAll(RegExp(r'/$'), '');
        return {
          ...AppHttpHeaders.forMediaUrl(null, pageUrl: base),
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        };
      case SearchSource.langmei:
        final s = widget.site;
        if (s != null) {
          final base = s.primaryHost.replaceAll(RegExp(r'/$'), '');
          return {
            ...AppHttpHeaders.forMediaUrl(null, pageUrl: base),
            'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          };
        }
        return AppHttpHeaders.browser;
      case SearchSource.generic:
        final s = widget.site;
        if (s != null) {
          final base = s.primaryHost.replaceAll(RegExp(r'/$'), '');
          return AppHttpHeaders.forMediaUrl(null, pageUrl: base);
        }
        return AppHttpHeaders.browser;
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
    _items = List<VideoItem>.from(widget.items);
    // Empty list: clamp(0, -1) throws; keep index 0 safely.
    _index = _items.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _items.length - 1);
    _pageCtrl = PageController(initialPage: _index);
    _titleText = _items.isEmpty ? '' : _items[_index].title;
    _autoRotate = AutoRotateController(onAction: _onAutoRotate);
    _settings = context.read<AppSettings>();
    _autoRotate!.enabled = _settings!.autoRotate;
    _settings!.addListener(_onSettingsChanged);
    _autoRotate!.start();
    // Start the first detail fetch immediately (one frame before play would)
    // — the play path shares the same in-flight request via _detailFor, so
    // the first frame opens without a duplicate fetch.
    unawaited(_prefetchDetail(_index));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canRun) _playIndex(_index);
    });
  }

  void _onSettingsChanged() {
    final s = _settings;
    if (!mounted || s == null) return;
    _autoRotate?.enabled = s.autoRotate;
  }

  @override
  void didPushNext() {
    _watchSession.leaving();
    _resumePlaybackOnRouteReturn =
        (_controller?.value.isPlaying ?? false) ||
        _pageLoading ||
        _browserPageUrl != null;
    unawaited(_pausePlaybackForRouteChange(releasePlayers: false));
  }

  @override
  void didPopNext() {
    _active = true;
    if (!_resumePlaybackOnRouteReturn || !mounted) return;
    _resumePlaybackOnRouteReturn = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canRun) {
        startPlaying();
      }
    });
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
    _autoRotate?.listening = true;
    _autoRotate?.start();
    if (_browserPageUrl != null) {
      // 网页播放态（含 Stripchat 直播 WebView）：没有原生解码器可拉起，
      // 只需唤醒直播 WebView 与屏幕常亮（与 video_feed_screen.startPlaying
      // 的 browser 分支同款）——否则路由/前台返回后 WebView 停在暂停帧。
      unawaited(StripchatLiveView.resumeLive().catchError((_) {}));
      if (_items.isNotEmpty) {
        _watchSession.resumed(
          _items[_index],
          siteId: _siteId,
          title: _detailCache[_index]?.title,
        );
      }
      WakelockPlus.enable();
      return;
    }
    final c = _controller;
    if (c != null && c.value.isInitialized) {
      // _pausePlaybackForRouteChange muted the controller before pausing;
      // re-apply the mute preference or a route return resumes silently.
      unawaited(c.setVolume(_muted ? 0 : 1).catchError((_) {}));
      PlaybackSolo.enforceSolo(c);
      unawaited(
        c
            .play()
            .then((_) {
              if (_canRun && identical(c, _controller)) {
                _recordPlaying();
                _startTimer();
              }
              _restartPreloading();
            })
            .catchError((_) {}),
      );
      WakelockPlus.enable();
      return;
    }
    if (_items.isNotEmpty) {
      unawaited(_playIndex(_index.clamp(0, _items.length - 1)));
    }
  }

  Future<void> _pausePlaybackForRouteChange({
    required bool releasePlayers,
  }) async {
    _active = false;
    _seq++;
    _progressTimer?.cancel();
    _progressTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _cancelBackgroundWork();
    final current = _controller;
    _autoRotate?.syncLandscapeMode(false);
    _autoRotate?.listening = false;
    _autoRotate?.stop();
    try {
      if (current != null) {
        // 静音与暂停各自独立兜底：合在一个 try 里时，setVolume 一旦抛
        // （平台异常被吞），pause 被跳过，仍在出声的控制器被留在路由下方。
        await current.setVolume(0);
      }
    } catch (_) {}
    try {
      if (current != null) {
        await current.pause();
      }
    } catch (_) {}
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
    if (_browserPageUrl != null) {
      // WebView 播放（含 Stripchat 直播）不归控制器管，路由压栈时也要压停，
      // 否则页面下方的直播在推流出声。
      unawaited(StripchatLiveView.pauseLive().catchError((_) {}));
    }
    WakelockPlus.disable();
    if (releasePlayers) {
      _controller = null;
    }
    if (releasePlayers && current != null) {
      try {
        await current.dispose();
      } catch (_) {}
    }
  }

  void _onAutoRotate(AutoRotateAction action, DeviceOrientation? side) {
    final chrome = _chrome;
    if (chrome == null || !mounted) {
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
    _settings?.removeListener(_onSettingsChanged);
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
    _hideTimer?.cancel();
    _slider.dispose();
    _curTime.dispose();
    _speedLabel.dispose();
    _totalTime.dispose();
    _pageCtrl.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  void stopPlaybackImmediately() {
    _watchSession.leaving();
    _active = false;
    _appInForeground = false;
    _resumePlaybackOnRouteReturn = false;
    _resumePlaybackOnForeground = false;
    _seq++;
    _progressTimer?.cancel();
    _progressTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _browserPageUrl = null;
    _autoRotate?.syncLandscapeMode(false);
    _autoRotate?.listening = false;
    _autoRotate?.stop();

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

  void _disposePreloadSync() {
    for (final slot in _preloadSlots) {
      _disposePreloadSlot(slot);
    }
  }

  /// Swap the buffered content of [src] into slot 0 so an already-buffered
  /// next video survives the slot reshuffle without re-initializing.
  void _promoteSlot(PreloadSlot src) {
    if (src.index == null || src.controller == null) return;
    if (_preloadSlots.isEmpty || identical(src, _preloadSlots.first)) return;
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

  /// Initialize or resize the preload slot list to the current slot count.
  void _ensurePreloadSlots() {
    final count = _preloadSlotCount;
    if (_preloadSlots.length < count) {
      _preloadSlots.addAll(
        List.generate(count - _preloadSlots.length, (_) => PreloadSlot()),
      );
    } else if (_preloadSlots.length > count) {
      for (var i = count; i < _preloadSlots.length; i++) {
        _disposePreloadSlot(_preloadSlots[i]);
      }
      _preloadSlots.removeRange(count, _preloadSlots.length);
    }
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

  VideoPlayerController _createNetworkPlayer(
    StreamQuality stream,
    String pageUrl,
  ) {
    final player = VideoPlayerController.networkUrl(
      Uri.parse(stream.url),
      httpHeaders: {
        ..._headers,
        ...AppHttpHeaders.forMediaUrl(
          stream.url,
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

  void _disposeInitializingPlayersSync() {
    final players = List<VideoPlayerController>.from(_initializingControllers);
    _initializingControllers.clear();
    for (final player in players) {
      unawaited(player.dispose().catchError((_) {}));
    }
  }

  void _restartPreloading() {
    if (!_canRun || _items.isEmpty) return;
    if (_preloadWaveSeq == _seq && _preloadWaveIndex == _index) {
      return;
    }
    _preloadWaveSeq = _seq;
    _preloadWaveIndex = _index;
    unawaited(_runPreloadCycle(_seq));
  }

  Future<void> _runPreloadCycle(int seq) async {
    // Details are cheap HTML fetches — start them all up front in parallel.
    for (var slot = 0; slot < _preloadSlotCount; slot++) {
      final index = _index + slot + 1;
      if (index >= _items.length) break;
      unawaited(_prefetchDetail(index));
    }
    // Media fills are heavy — run them ONE at a time so background
    // prebuffering never starves the video that is actually on screen.
    for (var slot = 0; slot < _preloadSlotCount; slot++) {
      if (seq != _seq || !_canRun) return;
      final index = _index + slot + 1;
      if (index >= _items.length) return;
      try {
        await _detailFor(index);
      } catch (_) {
        continue; // No detail (failed/unavailable) → nothing to preload.
      }
      if (seq != _seq || !_canRun) return;
      try {
        await _fillPreloadSlot(slot, index);
      } catch (_) {}
    }
  }

  void _cancelBackgroundWork() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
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

  /// See VideoFeedScreen: RotatedBox changes viewport → PageView offset drifts.
  void _schedulePageResync() {
    void pin() {
      if (!mounted || !_pageCtrl.hasClients || _items.isEmpty) return;
      final i = _index.clamp(0, _items.length - 1);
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
          _browserPageUrl != null;
      _seq++;
      _autoRotate?.listening = false;
      _autoRotate?.stop();
      _cancelBackgroundWork();
      final controller = _controller;
      if (controller != null) {
        unawaited(controller.pause().catchError((_) {}));
      }
      if (_browserPageUrl != null) {
        // WebView 播放（含 Stripchat 直播）后台必须压停，否则继续解码
        // 推流（发热+流量+音频继续出声）。
        unawaited(StripchatLiveView.pauseLive().catchError((_) {}));
      }
      WakelockPlus.disable();
      _stallTicks = 0;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 8000;
    } else if (state == AppLifecycleState.resumed) {
      _appInForeground = true;
      _stallTicks = 0;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 8000;
      if (!_active) return;
      _autoRotate?.listening = true;
      _autoRotate?.start();
      if (!_resumePlaybackOnForeground) return;
      _resumePlaybackOnForeground = false;
      startPlaying();
    }
  }

  Future<VideoDetail> _fetchDetail(String url, {VideoItem? item}) {
    switch (widget.source) {
      case SearchSource.x:
        return context.read<XvideosApi>().getVideoDetail(url);
      case SearchSource.zhong:
        return context.read<MitaoApi>().getVideoDetail(url);
      case SearchSource.huangguo:
        // 剧集条目已带直接播放地址，跳过详情抓取。
        final direct = item?.directUrl;
        if (direct != null && direct.isNotEmpty) {
          return Future.value(
            VideoDetail(
              url: item!.url,
              title: item.title,
              durationSec: 0,
              thumb: item.thumb,
              streams: [
                StreamQuality(
                  width: 1280,
                  height: 720,
                  url: direct,
                  referer: item.url,
                ),
              ],
            ),
          );
        }
        return context.read<HuangGuoApi>().getVideoDetail(url);
      case SearchSource.langmei:
        // 条目已带直接播放地址时跳过详情（与黄果同款快路径）。
        final lmDirect = item?.directUrl;
        if (lmDirect != null && lmDirect.isNotEmpty) {
          return Future.value(
            VideoDetail(
              url: item!.url,
              title: item.title,
              durationSec: 0,
              thumb: item.thumb,
              streams: [StreamQuality(width: 1280, height: 720, url: lmDirect)],
            ),
          );
        }
        final lmSite = widget.site;
        if (lmSite != null) {
          return context.read<LangmeiApi>().getVideoDetail(lmSite, url);
        }
        // 无站点配置（自定义解析入口兜底）：LangmeiApi 无状态，可临时构造。
        return LangmeiApi().getVideoDetail(
          SiteDef.customFromUrl(url, parserId: 'langmei'),
          url,
        );
      case SearchSource.ph:
        return context.read<PhubApi>().getVideoDetail(url);
      case SearchSource.generic:
        final s = widget.site;
        if (s != null) {
          return context.read<GenericSiteApi>().getVideoDetail(s, url);
        }
        return context.read<GenericSiteApi>().getCustomDetail(url);
    }
  }

  Future<void> _ensureMoreIfNearEnd(int page) async {
    if (widget.onLoadMore == null) return;
    if (_loadingMore) return;
    if (page < _items.length - 3) return;
    _loadingMore = true;
    try {
      final extra = await widget.onLoadMore!();
      if (!mounted || extra.isEmpty) return;
      final seen = <String>{for (final e in _items) e.viewkey};
      final add = <VideoItem>[];
      for (final e in extra) {
        if (seen.add(e.viewkey)) add.add(e);
      }
      if (add.isEmpty) return;
      setState(() {
        _items.addAll(add);
        // Soft cap search-feed list memory.
        const max = 200;
        if (_items.length > max) {
          final drop = _items.length - max;
          _items.removeRange(0, drop);
          _index = (_index - drop).clamp(0, _items.length - 1);
          // Rebased indices invalidate index-keyed state: a stale
          // _detailCache hit would play the wrong video's stream, and
          // preload/frozen slots alias the wrong items. Drop them all; they
          // re-arm on the next play/preload wave.
          _itemsEpoch++;
          _detailCache.clear();
          _inflightDetails.clear();
          _retried.clear();
          _browserOnlyRetried.clear();
          final staleFrozen = _frozenController;
          _frozenController = null;
          _frozenIndex = null;
          _frozenStreamHeight = 0;
          _disposePreloadSync();
          // 冻结槽指向的旧索引条目已随重基移除，控制器必须同步释放，
          // 否则每重基一次泄漏一个已初始化的解码器。
          if (staleFrozen != null) unawaited(_mutePauseDispose(staleFrozen));
          // Reset the wave marker too, or _restartPreloading() would
          // short-circuit on the stale (seq, index) and leave the next videos
          // unbuffered until the following swipe.
          _preloadWaveSeq = -1;
          _preloadWaveIndex = -1;
          // 索引已重基，旧的自动连播去重标记指向的是旧索引。
          _autoAdvancedPage = null;
          // 索引刚重基：作废捕获了旧索引的在途 _playIndex/预载填充，
          // 否则它们会把旧条目的详情/控制器提交到重基后的新条目上。
          // （与 video_feed_screen._trimItemsWindow 末尾的 _loadSeq++ 同理。）
          _seq++;
          if (_pageCtrl.hasClients) {
            try {
              _pageCtrl.jumpToPage(_index);
            } catch (_) {}
          }
          // 重基作废了在途播放(seq++)后,当前页可能停在"无控制器"状态:
          // 帧后重新发起播放(与 video_feed_screen._loadMore 末尾的重播同理),
          // 否则该页菊花转完就没有下文。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_canRun) return;
            if (_controller == null && _items.isNotEmpty) {
              _playIndex(_index.clamp(0, _items.length - 1));
            }
          });
        }
      });
    } catch (_) {
    } finally {
      _loadingMore = false;
    }
  }

  final Set<int> _retried = {};

  /// Auto-skip retries once per item, then parks on it with a toast — no
  /// endless skip loop on a dead feed.
  void _scheduleSkipToNext(int fromIndex) {
    if (!_retried.contains(fromIndex)) {
      _retried.add(fromIndex);
      _retryTimer?.cancel();
      _retryTimer = Timer(const Duration(milliseconds: 800), () {
        if (!_canRun) return;
        // _onPageChanged 不取消本定时器：用户在 800ms 内手动滑走时，
        // _index 可能还是旧值，必须以 PageView 实际所在页为准，否则重试
        // 会把播放强行拉回这条坏片、冻结用户正在看的那条。
        final page = _pageCtrl.hasClients ? _pageCtrl.page?.round() : null;
        if (page != null && page != fromIndex) return;
        _playIndex(fromIndex);
      });
      return;
    }
    if (mounted) {
      PlaybackHelpers.toast(
        context,
        '本条无法播放（已停止自动跳过，请手动上下滑）',
        duration: const Duration(seconds: 3),
      );
    }
  }

  /// Failure-safe play: any error escaping the play path must never surface as
  /// an unhandled async error from a Timer/PageView callback.
  Future<void> _playIndex(int index, {Duration? resumeFrom}) async {
    try {
      await _playIndexInner(index, resumeFrom: resumeFrom);
    } catch (e) {
      debugPrint('ePickle search _playIndex error: $e');
      if (mounted) {
        try {
          setState(() => _pageLoading = false);
        } catch (_) {}
      }
    }
  }

  /// 应用内 WebView 网页播放：释放全部解码器，把当前页切换为原生 WebView
  /// 渲染 [pageUrl]（竖滑手势不受影响）。流/详情链路失败时仍在原地给出
  /// 可看的画面，而不是黑屏跳过。
  Future<void> _playInAppBrowser(
    String pageUrl, {
    required String title,
  }) async {
    final mySeq = ++_seq;
    _progressTimer?.cancel();
    final players = <VideoPlayerController>[
      if (_controller != null) _controller!,
      if (_frozenController != null) _frozenController!,
      ..._initializingControllers,
    ];
    _controller = null;
    _frozenController = null;
    _frozenIndex = null;
    _initializingControllers.clear();
    _disposePreloadSync();
    for (final p in players.toSet()) {
      unawaited(_mutePauseDispose(p));
    }
    if (!mounted || mySeq != _seq || !_canRun) {
      WakelockPlus.disable();
      return;
    }
    setState(() {
      _pageLoading = false;
      _browserPageUrl = pageUrl;
      _titleText = title;
      _manualPaused = false;
    });
    _resetPlayheadTracking();
    _slider.value = 0;
    _curTime.value = '0:00';
    _totalTime.value = '-';
    _speedLabel.value = '网页';
    WakelockPlus.enable();
  }

  Future<void> _playIndexInner(int index, {Duration? resumeFrom}) async {
    if (!_canRun || index < 0 || index >= _items.length) return;
    final seq = ++_seq;
    final item = _items[index];
    if (_browserPageUrl != null) {
      // 新一轮真实播放开始：退出网页播放态（复播/重试/自动连播入口）。
      setState(() => _browserPageUrl = null);
    }
    // 归一化续播点：Duration.zero 等价于"从头播"，按无续播处理。
    final resume = (resumeFrom != null && resumeFrom > Duration.zero)
        ? resumeFrom
        : null;

    VideoPlayerController? preloaded;
    VideoDetail? preloadDetail;
    StreamQuality? preloadStream;
    int? frozenTargetHeight;
    var preloadSlot = -2; // -1 frozen, >=0 preload slot index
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
      final previousIndex = _index;
      final previousHeight = _currentStreamHeight;
      _controller = null;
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
      if (seq != _seq || !_canRun || !mounted) {
        try {
          await preloaded.dispose();
        } catch (_) {}
        return;
      }
      _index = index;
      _currentStreamHeight = preloadSlot == -1
          ? (frozenTargetHeight ?? 0)
          : (preloadStream?.height ?? 0);
      _stallTicks = 0;
      if (_sessionQualityCap == null) _stallLoweredForItem = false;
      _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 4000;
      _muted = context.read<AppSettings>().muted;
      unawaited(preloaded.setVolume(_muted ? 0 : 1).catchError((_) {}));
      if (seq != _seq || !_canRun) {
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
      setState(() {
        _pageLoading = false;
        _titleText = preloadDetail?.title ?? item.title;
        _totalTime.value = PlaybackHelpers.fmtDuration(dur);
      });
      // A fresh decoder starts at 0:00 as far as the platform is concerned.
      _resetPlayheadTracking();
      if (resume != null) {
        // Quality switch / auto-lower reusing this slot: the viewer's playhead
        // must come along. Without this the pooled controller silently played
        // from 0:00 (both a pinned seek and skip-intro are wrong here).
        _pinPlayhead(resume, dur);
      } else {
        _slider.value = 0;
        _curTime.value = '0:00';
      }
      _speedLabel.value = '';
      // ignore: unawaited_futures
      _ensureMoreIfNearEnd(index);
      if (resume == null && preloadDetail != null) {
        final s = context.read<AppSettings>();
        unawaited(
          PlaybackHelpers.skipIntro(
            preloaded,
            enabled: s.skipIntro && !widget.source.isShortDrama,
            fallbackDurationSec: preloadDetail.durationSec,
            minSec: s.skipIntroMinSec,
            tiers: s.skipIntroTiers,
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
      if (seq != _seq || !_canRun) {
        if (identical(_controller, preloaded)) _controller = null;
        // A newer play may have frozen this controller while we awaited
        // play(); never dispose what the frozen slot now owns.
        if (!identical(_frozenController, preloaded)) {
          try {
            await preloaded.pause().catchError((_) {});
            await preloaded.dispose();
          } catch (_) {}
        }
        return;
      }
      if (resume != null) {
        unawaited(_confirmResume(preloaded, resume));
      }
      _recordPlaying();
      _startTimer();
      WakelockPlus.enable();
      if (preloadDetail != null) {
        // ignore: unawaited_futures
        _translateTitleOnly(preloadDetail.title);
      }
      if (mounted) setState(() {});

      // If slot 0 was consumed, shift any slot already holding index+1 into
      // slot 0 so the buffered controller survives the reshuffle; then fill
      // every slot uniformly.
      if (_multiPreload) {
        if (_preloadSlots.isNotEmpty &&
            _preloadSlots.first.index != index + 1) {
          for (var i = 1; i < _preloadSlots.length; i++) {
            if (_preloadSlots[i].index == index + 1) {
              _promoteSlot(_preloadSlots[i]);
              break;
            }
          }
        }
        // Re-run the (sequential) preload wave for the window after the new
        // current index.
        _restartPreloading();
      } else {
        unawaited(_fillPreloadSlot(0, index + 1));
        unawaited(_prefetchDetail(index + 2));
      }

      _prunePageState(index);
      return;
    }

    _trimPreloadState(index);

    final previous = _controller;
    final previousIndex = _index;
    final previousHeight = _currentStreamHeight;
    _controller = null;
    if (previous != null) {
      await _freezePrevious(previous, previousIndex, previousHeight);
    }
    if (seq != _seq || !_canRun || !mounted) return;

    setState(() {
      _pageLoading = true;
      _index = index;
      _titleText = item.title;
      if (resume == null) _totalTime.value = '0:00';
    });
    if (resume == null) {
      _slider.value = 0;
      _curTime.value = '0:00';
    } else {
      // 续播重载（切清晰度 / 卡顿自动降档）期间进度条、时间与总时长都保持
      // 原样，不掉回 0:00 —— 否则用户看到的就是"重新载入了视频"。
      _pinPlayhead(resume);
    }

    // Fire load-more early so swipe never dead-ends
    // ignore: unawaited_futures
    _ensureMoreIfNearEnd(index);

    VideoDetail detail;
    try {
      // Shares the in-flight fetch with the initState prefetch — no duplicate
      // request when play starts while a prefetch is running.
      detail = await _detailFor(index).timeout(const Duration(seconds: 8));
      _maybeExpandSeries(item, index);
    } catch (e) {
      if (mounted && seq == _seq) {
        setState(() => _pageLoading = false);
        PlaybackHelpers.toast(
          context,
          '详情加载失败：${PlaybackHelpers.friendlyError(e)}',
        );
        _scheduleSkipToNext(index);
      }
      return;
    }
    if (seq != _seq || !_canRun || !mounted) {
      // 播放被作废(重基/生命周期)时清掉本条播放挂起的加载态,否则该页
      // 的菊花永久旋转。
      if (mounted && _pageLoading) {
        setState(() => _pageLoading = false);
      }
      return;
    }

    if (detail.countryBlocked) {
      setState(() => _pageLoading = false);
      PlaybackHelpers.toast(context, '该视频在当前地区不可用，已跳过');
      _scheduleSkipToNext(index);
      return;
    }
    if (detail.unavailable) {
      setState(() => _pageLoading = false);
      PlaybackHelpers.toast(context, '视频不可用，已跳过');
      _scheduleSkipToNext(index);
      return;
    }

    // 浏览器兜底详情先重抓一次原生流（每个条目最多一次），仍失败才开
    // WebView——修复"突然全变网页、退出重进才好"。
    detail = await _refreshBrowserOnlyDetail(index, item, detail);
    if (seq != _seq || !_canRun || !mounted) return;

    final cap = _effectiveQualityCap;
    final candidates = PlaybackHelpers.streamCandidates(detail, cap);
    if (candidates.isEmpty) {
      // 网页播放兜底（与 video_feed_screen 同款）：合作站（Qorno/FuQ/iXXX/
      // PornKai…）的落地页静态提取不到流时，直接用应用内 WebView 打开
      // 原播放页——浏览器能播的这里也能播，不再一律跳过。
      _webviewFallbackStreak++;
      final page = detail.browserPlaybackUrl?.trim().isNotEmpty == true
          ? detail.browserPlaybackUrl!.trim()
          : item.url;
      if (page.startsWith('http')) {
        await _playInAppBrowser(
          page,
          title: detail.title.isNotEmpty ? detail.title : item.title,
        );
        return;
      }
      setState(() => _pageLoading = false);
      PlaybackHelpers.toast(context, '无可用播放地址，已跳过');
      _scheduleSkipToNext(index);
      return;
    }

    _restartPreloading();

    VideoPlayerController? player;
    StreamQuality? stream;
    // 激进预加载接洽：该条目首候选流若已有预热好的解码器（整条"详情→选流
    // →解码器初始化"链已在首页空闲时完成），直接收编跳过 initialize；条目
    // 或流不匹配则 take() 返回 null，走原有冷启动路径，互不影响。
    final adopted = MediaPrewarm.instance.take(item.url, candidates.first.url);
    if (adopted != null) {
      if (adopted.value.isInitialized) {
        player = adopted;
        stream = candidates.first;
      } else {
        await adopted.dispose().catchError((_) {});
      }
    }
    // 防级联（与 video_feed_screen 同款）：上一条刚掉进 WebView 兜底时，
    // 给本条更大的原生重试预算（22s/3 候选），打破"条条跳网页"级联。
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
      player == null && i < candidates.length && i < maxCandidates;
      i++
    ) {
      final c = candidates[i];
      if (seq != _seq || !_canRun) {
        await player?.dispose();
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
      if (mounted && seq == _seq) {
        // 解码器两连败：与"流为空"一致走网页播放兜底（原页面在 WebView
        // 里往往能播），而不是直接跳过。
        _webviewFallbackStreak++;
        final page = detail.browserPlaybackUrl?.trim().isNotEmpty == true
            ? detail.browserPlaybackUrl!.trim()
            : (detail.url.startsWith('http') ? detail.url : item.url);
        if (page.startsWith('http')) {
          await _playInAppBrowser(
            page,
            title: detail.title.isNotEmpty ? detail.title : item.title,
          );
          return;
        }
        setState(() => _pageLoading = false);
        // Proxy is auto-followed from the system route; there is no in-app
        // proxy settings UI — direct the user to TUN / system proxy instead.
        PlaybackHelpers.toast(
          context,
          '播放失败。有列表播不动：开 TUN 或检查系统代理',
          duration: const Duration(seconds: 3),
        );
        _scheduleSkipToNext(index);
      }
      return;
    }
    if (seq != _seq || !_canRun) {
      await player.dispose();
      return;
    }
    // 原生播放成功：级联计数清零。
    _webviewFallbackStreak = 0;

    _currentStreamHeight = stream.height;
    _stallTicks = 0;
    if (_sessionQualityCap == null) _stallLoweredForItem = false;
    _stallArmedAfterMs = DateTime.now().millisecondsSinceEpoch + 4000;
    if (!mounted) {
      await player.dispose();
      return;
    }
    _muted = context.read<AppSettings>().muted;
    unawaited(player.setVolume(_muted ? 0 : 1).catchError((_) {}));
    if (seq != _seq || !_canRun) {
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
      _slider.value = 0;
      _curTime.value = '0:00';
      final s = context.read<AppSettings>();
      unawaited(
        PlaybackHelpers.skipIntro(
          player,
          enabled: s.skipIntro && !widget.source.isShortDrama,
          fallbackDurationSec: detail.durationSec,
          minSec: s.skipIntroMinSec,
          tiers: s.skipIntroTiers,
        ),
      );
    }
    PlaybackSolo.enforceSolo(player);
    await player.play();
    if (seq != _seq || !_canRun) {
      if (identical(_controller, player)) _controller = null;
      // A newer play may have already frozen this controller into the frozen
      // slot while we awaited play(); disposing it here would poison that
      // slot with a dead controller. Only dispose when we still own it.
      if (!identical(_frozenController, player)) {
        await player.pause().catchError((_) {});
        await player.dispose().catchError((_) {});
      }
      return;
    }
    if (resume != null) {
      unawaited(_confirmResume(ready, resume));
    }
    // _restartPreloading() above already launched the wave covering
    // index+1..+3; scheduling the same slots again here races it and leaks a
    // second initialized controller per swipe.
    _trimPreloadState(index);
    _recordPlaying();
    _startTimer();
    WakelockPlus.enable();
    // ignore: unawaited_futures
    _translateTitleOnly(detail.title);
    if (mounted) setState(() {});

    // Clean up old detail cache to prevent memory growth
    _prunePageState(index);
  }

  Future<void> _translateTitleOnly(String title) async {
    if (title.isEmpty) return;
    // 直播站标题是主播名,不翻译(与 video_feed 的守卫一致)。
    if (widget.site?.kind == SiteKind.live) return;
    // 翻译是一次网络往返，期间用户可能已滑到下一条：seq 已变或标题栏已
    // 换成别的标题时，不能把旧标题的译文盖上去。
    final seq = _seq;
    if (!Translator.needsTranslation(title)) {
      if (mounted && seq == _seq) setState(() => _titleText = title);
      return;
    }
    try {
      final zh = await context.read<Translator>().enToZh(title);
      if (!mounted || zh.isEmpty || seq != _seq) return;
      final i = _index;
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
      if (mounted && _titleText == title) setState(() => _titleText = zh);
    } catch (_) {}
  }

  /// Shared in-flight detail fetches so concurrent callers (play path,
  /// prefetch, preload wave) reuse ONE network round-trip per index instead
  /// of racing duplicate requests.
  final Map<int, Future<VideoDetail>> _inflightDetails = {};

  /// Resolve the detail for [index]: cache hit → in-flight hit → fetch.
  /// The commit back into [_detailCache] is guarded by the item URL captured
  /// at start so a list rebase mid-fetch cannot attach the result to a
  /// different video.
  Future<VideoDetail> _detailFor(int index) {
    final cached = _detailCache[index];
    if (cached != null) return Future.value(cached);
    final inFlight = _inflightDetails[index];
    if (inFlight != null) return inFlight;
    if (index < 0 || index >= _items.length) {
      return Future.error(StateError('detail index out of range: $index'));
    }
    final item = _items[index];
    final url = item.url;
    // Home-screen prewarm may have fetched this detail already (same video
    // opened via a feed card earlier in the session).
    final prewarmed = item.episode == null && item.directUrl == null
        ? FeedDetailCache.take(url)
        : null;
    if (prewarmed != null) {
      _detailCache[index] = prewarmed;
      return Future.value(prewarmed);
    }
    late final Future<VideoDetail> future;
    future = _fetchDetail(url, item: item)
        .then((detail) {
          if (mounted &&
              identical(_inflightDetails[index], future) &&
              index < _items.length &&
              _items[index].viewkey == item.viewkey) {
            _detailCache[index] = detail;
            _maybeExpandSeries(item, index);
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

  /// 缓存详情只有 WebView 兜底地址时，开网页前重抓一次原生流（每个条目
  /// 最多一次）。见 video_feed_screen 同名方法的说明。
  Future<VideoDetail> _refreshBrowserOnlyDetail(
    int index,
    VideoItem item,
    VideoDetail detail,
  ) async {
    if (detail.streams.isNotEmpty) return detail;
    if (detail.browserPlaybackUrl?.isNotEmpty != true) return detail;
    if (!_browserOnlyRetried.add(item.viewkey)) return detail;
    try {
      final fresh = await _fetchDetail(
        item.url,
        item: item,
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

  /// Fire-and-forget prefetch; shares its request via [_detailFor].
  Future<void> _prefetchDetail(int index) async {
    if (!_canRun || index < 0 || index >= _items.length) return;
    if (_detailCache.containsKey(index)) return;
    try {
      final d = await _detailFor(index);
      if (d.countryBlocked || d.unavailable) return;
      _prunePageState(_index);
    } catch (_) {
      // Ignore errors in prefetch
    }
  }

  /// 黄果短剧是"整部剧"而非单个视频：详情抓取到集列表后，
  /// 把 2..N 集插入当前条目之后，使上滑按 1,2,3… 顺序播放。
  void _maybeExpandSeries(VideoItem item, int index) {
    if (!widget.source.isShortDrama) return;
    if (item.episode != null) return;
    if (index < 0 || index >= _items.length) return;
    if (_items[index].url != item.url) return;
    if (!_expandedSeries.add(item.url)) return;
    final episodes = context.read<HuangGuoApi>().episodesFor(item.url);
    if (episodes == null || episodes.length < 2) {
      _expandedSeries.remove(item.url);
      return;
    }
    final tail = episodes.sublist(1);
    _itemsEpoch++;
    if (mounted) {
      setState(() {
        _items.insertAll(index + 1, tail);
      });
    } else {
      _items.insertAll(index + 1, tail);
    }
    // 插入后旧索引错位：清掉索引缓存与预载，按新列表重新预取。
    _detailCache.removeWhere((k, _) => k > index);
    _inflightDetails.clear();
    _preloadWaveSeq = -1;
    _preloadWaveIndex = -1;
    _disposePreloadSync();
    _restartPreloading();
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
            index == _index) {
          return;
        }
        if (slot.index == index && slot.controller != null) return;
        final seq = _seq;
        final epoch = _itemsEpoch;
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
        if (seq != _seq || !_canRun) return;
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
          if (slot.retries < 2 &&
              seq == _seq &&
              epoch == _itemsEpoch &&
              _canRun) {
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
        if (seq != _seq || !_canRun || epoch != _itemsEpoch) {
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

  Future<void> _freezePrevious(
    VideoPlayerController controller,
    int index,
    int streamHeight,
  ) async {
    // 并发 _playIndex 竞态护栏：冻结过程中的多次 await 之间若又启动了新
    // 一轮播放（_seq 已变），本轮的迟到写回会覆盖新播放刚停进冻结槽的
    // 控制器。入口记下 seq，末尾复核——过期则本控制器已是孤儿，静默
    // 释放、不碰冻结槽（与下方 !_canRun 分支同型）。
    final seq = _seq;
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
    if (seq != _seq) {
      try {
        await controller.dispose();
      } catch (_) {}
      return;
    }
    _frozenController = controller;
    _frozenIndex = index;
    _frozenStreamHeight = streamHeight;
  }

  void _startTimer() {
    final ctrl = _controller;
    if (ctrl == null || !_canRun) return;
    _progressTimer?.cancel();
    var lastTickMs = 0;
    var lastPosMs = 0.0;
    var lastBufferedMs = 0.0;
    _smoothedSpeedKbps = 0;
    _speedSamples = 0;
    _speedLabel.value = '';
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

      final fallback = (_index >= 0 && _detailCache.containsKey(_index))
          ? (_detailCache[_index]?.durationSec ?? 0)
          : 0;
      final dur = PlaybackHelpers.effectiveDuration(
        ctrl,
        fallbackSec: fallback,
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
      // 短剧按剧集播放：一集播完自动接下一集（同一部剧 1,2,3…）。
      if (trusted != null &&
          widget.source.isShortDrama &&
          ctrl.value.isPlaying &&
          trusted.inMilliseconds >= dur.inMilliseconds - 600) {
        _maybeAutoNextEpisode();
      }
      final ranges = ctrl.value.buffered;
      final bufferedMs = ranges.isEmpty
          ? 0.0
          : ranges.last.end.inMilliseconds.toDouble();
      if (trusted != null) {
        final posMs = trusted.inMilliseconds.toDouble();
        if (lastTickMs > 0) {
          final dMs = now - lastTickMs;
          final dPlayed = posMs - lastPosMs;
          final downloaded = (bufferedMs - lastBufferedMs + dPlayed).clamp(
            0.0,
            double.infinity,
          );
          if (dMs > 0 && downloaded > 0) {
            // 与 video_feed_screen 同款：基准按当前流高度取（硬编码 1500
            // 会把 1080p 的正常吞吐标成 3 倍速、把 240p 的慢速标成正常）。
            final baseSpeed = PlaybackHelpers.estimateBaseSpeed(
              _currentStreamHeight,
            ).toDouble();
            final sample = (baseSpeed * (downloaded / dMs).clamp(0.0, 3.0))
                .clamp(0, 12000)
                .toDouble();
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
              final label =
                  '${_smoothedSpeedKbps.round().clamp(0, 20000)} Kbps';
              if (label != _speedLabel.value) {
                _speedLabel.value = label;
              }
            }
          }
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
        lastTickMs = now;
        lastPosMs = posMs;
        lastBufferedMs = bufferedMs;
      } else {
        // 位置不可信：速度与卡顿都需要真实位移，重新起算基线，别把垃圾喂进去
        // （否则一次假 0 会被算成"播放中位置不走"，直接触发自动降档）。
        lastTickMs = 0;
        lastBufferedMs = 0;
      }
      if (shown == null) return;
      _lastGoodPos = shown;
      _slider.value = (shown.inMilliseconds / dur.inMilliseconds).clamp(
        0.0,
        1.0,
      );
      _curTime.value = PlaybackHelpers.fmtDuration(shown);
      final t = PlaybackHelpers.fmtDuration(dur);
      if (t != _totalTime.value) _totalTime.value = t;
    });
  }

  /// 剧集结束自动接下一集（每集只触发一次，避免计时器重复调度）。
  int? _autoAdvancedPage;

  void _maybeAutoNextEpisode() {
    // Caller only invokes this for short-drama series near episode end.
    final i = _index;
    if (i >= _items.length - 1) return;
    if (_autoAdvancedPage == i) return;
    if (!mounted || !_pageCtrl.hasClients) return;
    _autoAdvancedPage = i;
    try {
      _pageCtrl.animateToPage(
        i + 1,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    } catch (_) {}
  }

  /// 长按 3 倍速：按住加速，松手还原，左上角淡显“3倍速播放中”。
  void _onLongPressBoost(bool active) {
    if (mounted) setState(() => _speedBoostActive = active);
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    unawaited(c.setPlaybackSpeed(active ? 3.0 : 1.0).catchError((_) {}));
  }

  void _onPageChanged(int page) {
    if (_resyncingPage) return;
    if (page == _index) return;
    _watchSession.leaving();
    _autoAdvancedPage = null;
    _speedBoostActive = false;
    _manualPaused = false;
    // Stall auto-lower is per-item only.
    _sessionQualityCap = null;
    _stallLoweredForItem = false;
    _stallTicks = 0;
    if (_browserPageUrl != null) {
      // 翻页离开网页播放：立即退出浏览器态（新页要么直接解码播放，
      // 要么走各自的兜底）。
      setState(() => _browserPageUrl = null);
      WakelockPlus.disable();
    }
    _prunePageState(page);
    _playIndex(page);
    // ignore: unawaited_futures
    _ensureMoreIfNearEnd(page);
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
      _slider.value = (target.inMilliseconds / t.inMilliseconds).clamp(
        0.0,
        1.0,
      );
    }
    _curTime.value = PlaybackHelpers.fmtDuration(target);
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

  void _onSeekPreview(double v) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final durMs = c.value.duration.inMilliseconds;
    if (durMs <= 0) return;
    final ms = (durMs * v).round();
    _slider.value = v.clamp(0.0, 1.0);
    _curTime.value = PlaybackHelpers.fmtDuration(Duration(milliseconds: ms));
  }

  Future<void> _onSeekCommit(double v) async {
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
    final ms = (durMs * target).round();
    _seeking = true;
    // Pin the bar to the requested target: the player's own position cannot be
    // used to paint progress right after a seek (iOS reports an unknown time,
    // which lands near 0, until the seeked-to segment is decoded). The progress
    // timer releases the pin on the first reading that agrees with it.
    _pinPlayhead(Duration(milliseconds: ms), Duration(milliseconds: durMs));
    try {
      // Timeout a hanging seek so _seeking can never wedge the progress bar.
      await c
          .seekTo(Duration(milliseconds: ms))
          .timeout(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 120));
    } catch (_) {
    } finally {
      if (mounted) _seeking = false;
    }
  }

  void _toggleMute() {
    _muted = !_muted;
    if (_browserPageUrl != null) {
      // WebView 播放没有原生控制器可调 setVolume，静音要走平台层。
      unawaited(StripchatLiveView.setMuted(_muted).catchError((_) {}));
    } else {
      unawaited(_controller?.setVolume(_muted ? 0 : 1).catchError((_) {}));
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
      if (mounted) _seeking = false;
    }
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;

    _seeking = true;
    setState(() {
      // 用 localPosition：旋转全屏（RotatedBox）下手势识别器按旋转后的本地
      // 轴上报，globalPosition 的 dx 几乎不变，预览会卡在 0 秒。
      _dragStartX = details.localPosition.dx;
      // 拖动基准取进度条上显示的可信播放头，而不是平台原始读数：seek 换段
      // 期间平台会报 ~0，拿它当基准会让一次小幅滑动把中段的视频拉回开头。
      final durMs = ctrl.value.duration.inMilliseconds;
      final ratio = _slider.value.clamp(0.0, 1.0);
      _dragStartPosition = durMs > 0
          ? Duration(milliseconds: (durMs * ratio).round())
          : ctrl.value.position;
      _seekPreviewText = '';
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (_dragStartX == null || _dragStartPosition == null) {
      return;
    }
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;

    final deltaX = details.localPosition.dx - _dragStartX!;
    final screenWidth = MediaQuery.of(context).size.width;

    final secondsPerScreenWidth = 360.0;
    final deltaSec = (deltaX / screenWidth * secondsPerScreenWidth).round();

    final newPos = _dragStartPosition! + Duration(seconds: deltaSec);
    final duration = ctrl.value.duration;
    final clampedPos = Duration(
      milliseconds: newPos.inMilliseconds.clamp(0, duration.inMilliseconds),
    );
    final ratio = duration.inMilliseconds > 0
        ? (clampedPos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    String formatTime(Duration d) {
      final min = d.inMinutes;
      final sec = d.inSeconds % 60;
      return '$min:${sec.toString().padLeft(2, '0')}';
    }

    setState(() {
      _dragTargetPosition = clampedPos;
      if (deltaSec > 0) {
        _seekPreviewText = '+$deltaSec秒 → ${formatTime(clampedPos)}';
      } else if (deltaSec < 0) {
        _seekPreviewText = '$deltaSec秒 → ${formatTime(clampedPos)}';
      } else {
        _seekPreviewText = formatTime(clampedPos);
      }
    });
    _onSeekPreview(ratio);
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (_dragStartX == null || _dragStartPosition == null) {
      return;
    }
    final ctrl = _controller;
    final targetPos = _dragTargetPosition ?? _dragStartPosition!;
    setState(() {
      _dragStartX = null;
      _dragStartPosition = null;
      _dragTargetPosition = null;
      _seekPreviewText = '';
    });
    if (ctrl == null || !ctrl.value.isInitialized) {
      _seeking = false;
      return;
    }

    final durMs = ctrl.value.duration.inMilliseconds;
    final ratio = durMs > 0
        ? (targetPos.inMilliseconds / durMs).clamp(0.0, 1.0)
        : 0.0;
    // ignore: unawaited_futures
    _onSeekCommit(ratio);
  }

  /// Gesture arena lost (e.g. system gesture interrupt) — the drag never
  /// "ends", so reset drag state here or _seeking stays true and freezes the
  /// progress bar until the next successful drag.
  void _onHorizontalDragCancel() {
    if (_dragStartX == null && _dragStartPosition == null && !_seeking) {
      return;
    }
    setState(() {
      _dragStartX = null;
      _dragStartPosition = null;
      _dragTargetPosition = null;
      _seekPreviewText = '';
    });
    _seeking = false;
  }

  void _onTapScreen() {
    final chrome = _chrome;
    if (chrome == null || !chrome.immersive) return;
    setState(() {
      _showExitButton = !_showExitButton;
    });

    _hideTimer?.cancel();
    _hideTimer = null;
    if (_showExitButton) {
      // Cancellable Timer: rapid taps must not stack stale hide futures.
      _hideTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && _showExitButton) {
          setState(() {
            _showExitButton = false;
          });
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final immersive = context.select<PlayerChrome, bool>((c) => c.immersive);
    final showSearchBackButton =
        defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.windows ||
        context.select<AppSettings, bool>((s) => s.showSearchBackButton);
    final showFullscreenButton =
        defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.windows ||
        context.select<AppSettings, bool>((s) => s.showFullscreenButton);
    final showMuteButton =
        defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.windows ||
        context.select<AppSettings, bool>((s) => s.showMuteButton);
    final showFFButton =
        widget.site?.kind != SiteKind.live &&
        defaultTargetPlatform == TargetPlatform.windows;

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
        extendBodyBehindAppBar: true,
        appBar: null,
        body: chrome.wrapBody(
          context,
          GestureDetector(
            onTap: () {
              if (_chrome?.immersive == true) {
                _onTapScreen();
              } else {
                final c = _controller;
                if (c == null || !c.value.isInitialized) return;
                if (c.value.isPlaying) {
                  unawaited(c.pause().catchError((_) {}));
                  if (mounted) setState(() => _manualPaused = true);
                } else {
                  PlaybackSolo.enforceSolo(c);
                  // 路由往返（_pausePlaybackForRouteChange）会把控制器压成
                  // 静音；手动暂停后返回不走 startPlaying 的音量恢复，点击
                  // 续播前必须按用户静音偏好重新应用，否则无声播放还显示
                  // 未静音图标。
                  unawaited(c.setVolume(_muted ? 0 : 1).catchError((_) {}));
                  unawaited(
                    c
                        .play()
                        .then((_) {
                          if (_canRun && identical(c, _controller)) {
                            _watchSession.resumed(
                              _items[_index],
                              siteId: _siteId,
                              title: _detailCache[_index]?.title,
                            );
                          }
                        })
                        .catchError((_) {}),
                  );
                  if (mounted) setState(() => _manualPaused = false);
                }
              }
            },
            onLongPressStart: (_) => _onLongPressBoost(true),
            onLongPressEnd: (_) => _onLongPressBoost(false),
            onLongPressCancel: () => _onLongPressBoost(false),
            onHorizontalDragStart: _onHorizontalDragStart,
            onHorizontalDragUpdate: _onHorizontalDragUpdate,
            onHorizontalDragEnd: _onHorizontalDragEnd,
            onHorizontalDragCancel: _onHorizontalDragCancel,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Landscape: never use PageView — RotatedBox viewport change
                // maps pixel offset to page 0 (first thumb) while audio keeps
                // playing the real controller. Portrait: vertical swipe feed.
                if (immersive)
                  Builder(
                    builder: (_) {
                      if (_browserPageUrl != null) {
                        // 网页播放：原生 WebView 渲染合作站页面。竖滑手势
                        // 交给 PageView（外层），WebView 吃 IgnorePointer。
                        return ColoredBox(
                          color: Colors.black,
                          child: IgnorePointer(
                            ignoring:
                                defaultTargetPlatform != TargetPlatform.windows,
                            child: StripchatLiveView(
                              roomUrl: _browserPageUrl!,
                              muted: _muted,
                              stripchatMode: false,
                              onPlaying: _recordPlaying,
                            ),
                          ),
                        );
                      }
                      final c = _controller;
                      if (c != null && c.value.isInitialized) {
                        return ColoredBox(
                          color: Colors.black,
                          child: playbackSurface(c),
                        );
                      }
                      final thumb = (_index >= 0 && _index < _items.length)
                          ? _items[_index].thumb
                          : null;
                      return Container(
                        color: const Color(0xFF1A1A1A),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (thumb != null && thumb.isNotEmpty)
                              CachedNetworkImage(
                                imageUrl: thumb,
                                httpHeaders: AppHttpHeaders.forMediaUrl(thumb),
                                fit: BoxFit.cover,
                                memCacheWidth: 720,
                                placeholder: (_, __) =>
                                    const ColoredBox(color: Color(0xFF1A1A1A)),
                                errorWidget: (_, __, ___) =>
                                    const SizedBox.shrink(),
                              ),
                            if (_pageLoading)
                              const Center(child: CircularProgressIndicator()),
                          ],
                        ),
                      );
                    },
                  )
                else
                  PageView.builder(
                    controller: _pageCtrl,
                    scrollDirection: Axis.vertical,
                    itemCount: _items.length,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (_, i) {
                      if (i == _index && _browserPageUrl != null) {
                        // 网页播放：原生 WebView 渲染合作站页面。
                        return ColoredBox(
                          color: Colors.black,
                          child: IgnorePointer(
                            ignoring:
                                defaultTargetPlatform != TargetPlatform.windows,
                            child: StripchatLiveView(
                              roomUrl: _browserPageUrl!,
                              muted: _muted,
                              stripchatMode: false,
                              onPlaying: _recordPlaying,
                            ),
                          ),
                        );
                      }
                      if (i == _index &&
                          _controller != null &&
                          _controller!.value.isInitialized) {
                        return ColoredBox(
                          color: Colors.black,
                          child: playbackSurface(_controller!),
                        );
                      }
                      final thumb = _items[i].thumb;
                      return Container(
                        color: const Color(0xFF1A1A1A),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (thumb != null && thumb.isNotEmpty)
                              CachedNetworkImage(
                                imageUrl: thumb,
                                httpHeaders: AppHttpHeaders.forMediaUrl(thumb),
                                fit: BoxFit.cover,
                                memCacheWidth: 720,
                                placeholder: (_, __) =>
                                    const ColoredBox(color: Color(0xFF1A1A1A)),
                                errorWidget: (_, __, ___) =>
                                    const SizedBox.shrink(),
                              ),
                            if (i == _index && _pageLoading)
                              const Center(child: CircularProgressIndicator()),
                          ],
                        ),
                      );
                    },
                  ),
                // 横屏手势进度预览
                if (_seekPreviewText.isNotEmpty)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _seekPreviewText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                if ((!immersive || _showExitButton) && _items.isNotEmpty)
                  VideoLikeButton(
                    item: _items[_index],
                    siteId: _siteId,
                    immersive: immersive,
                  ),
                if (mobilePlayer && showMuteButton)
                  MobileMuteButton(
                    immersive: immersive,
                    muted: _muted,
                    onPressed: _toggleMute,
                  ),
                if (immersive) ...[
                  // 横屏：点击屏幕显示/隐藏控制栏
                  if (_showExitButton) ...[
                    // 退出按钮
                    if (showFullscreenButton)
                      Positioned(
                        right: 16,
                        top: 16,
                        child: SafeArea(
                          child: GestureDetector(
                            onTap: _toggleFullscreen,
                            child: Icon(
                              Icons.fullscreen_exit,
                              color: Colors.white.withValues(alpha: 0.5),
                              size: 28,
                              shadows: const [
                                Shadow(color: Colors.black45, blurRadius: 4),
                              ],
                            ),
                          ),
                        ),
                      ),
                    // 设置按钮
                    if (widget.site?.kind != SiteKind.live)
                      Positioned(
                        left: 16,
                        top: 16,
                        child: SafeArea(
                          child: GestureDetector(
                            onTap: _openPlayerSettings,
                            child: Icon(
                              Icons.settings,
                              color: Colors.white.withValues(alpha: 0.5),
                              size: 28,
                              shadows: const [
                                Shadow(color: Colors.black45, blurRadius: 4),
                              ],
                            ),
                          ),
                        ),
                      ),
                    // 进度条
                    if (widget.site?.kind != SiteKind.live)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: SafeArea(
                          // 进度条每 200ms 重画一次（ValueNotifier 驱动），
                          // RepaintBoundary 把变更限制在独立图层，避免整页
                          // 视频画面跟随重合成。
                          child: RepaintBoundary(
                            child: FeedProgressBar(
                              slider: _slider,
                              curTime: _curTime,
                              totalTime: _totalTime,
                              onChanged: _onSeekPreview,
                              onChangeStart: (_) {
                                _seeking = true;
                              },
                              onChangeEnd: (v) {
                                // ignore: unawaited_futures
                                _onSeekCommit(v);
                              },
                            ),
                          ),
                        ),
                      ),
                  ],
                ] else ...[
                  Positioned(
                    left: defaultTargetPlatform == TargetPlatform.windows
                        ? 54
                        : 12,
                    right: defaultTargetPlatform == TargetPlatform.windows
                        ? 200
                        : 12,
                    top: 8,
                    child: SafeArea(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _titleText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 14,
                              shadows: [
                                Shadow(color: Colors.black87, blurRadius: 4),
                              ],
                            ),
                          ),
                          ValueListenableBuilder<String>(
                            valueListenable: _speedLabel,
                            builder: (_, speedLabel, __) {
                              if (immersive || speedLabel.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  speedLabel,
                                  style: TextStyle(
                                    color: const Color(
                                      0xFF66D9A0,
                                    ).withValues(alpha: 0.45),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              );
                            },
                          ),
                          if (_manualPaused &&
                              (_controller?.value.isInitialized ?? false) &&
                              !(_controller?.value.isPlaying ?? true))
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: const [
                                    Text(
                                      '已暂停',
                                      style: TextStyle(
                                        color: Color(0x73FFFFFF),
                                        fontSize: 11,
                                      ),
                                    ),
                                    SizedBox(width: 3),
                                    Icon(
                                      Icons.pause_circle_outline,
                                      size: 13,
                                      color: Color(0x73FFFFFF),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  // 竖屏：全屏按钮（半透明，无背景）
                  if (showSearchBackButton)
                    Positioned(
                      left: 10,
                      top: 52,
                      child: SafeArea(
                        child: _MinimalButton(
                          storageKey: 'search_back_button_normal',
                          defaultOffset: const Offset(10, 52),
                          icon: Icons.arrow_back_ios_new,
                          iconAlpha: 0.3,
                          showShadow: false,
                          onTap: _exitAfterStopping,
                        ),
                      ),
                    ),
                  // 竖屏：设置按钮（半透明，无背景；与标题同行）
                  if (widget.site?.kind != SiteKind.live)
                    Positioned(
                      right: 10,
                      top: 8,
                      child: SafeArea(
                        child: _MinimalButton(
                          storageKey: 'search_settings_button_normal',
                          defaultOffset: const Offset(10, 52),
                          icon: Icons.settings,
                          iconAlpha: 0.18,
                          onTap: _openPlayerSettings,
                        ),
                      ),
                    ),
                  Positioned(
                    right: 10,
                    top: 96,
                    child: SafeArea(
                      child: showFullscreenButton
                          ? Opacity(
                              opacity: 0.42,
                              child: _MinimalButton(
                                storageKey: 'search_fullscreen_button_normal',
                                defaultOffset: const Offset(10, 96),
                                icon: Icons.fullscreen,
                                onTap: _toggleFullscreen,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                  // 竖屏：快进 45 秒按钮（半透明，无背景，左下角，图标 3 倍）
                  Positioned(
                    left: 10,
                    bottom: Forward45Icon.portraitBottom,
                    child: SafeArea(
                      child: showFFButton
                          ? _MinimalButton(
                              storageKey: 'search_ff_button_normal',
                              defaultOffset: const Offset(
                                10,
                                Forward45Icon.portraitBottom,
                              ),
                              icon: Icons.fast_forward,
                              iconSize: 84,
                              numeral: '45',
                              iconAlpha: Forward45Icon.idleAlpha,
                              showShadow: false,
                              onTap: _fastForward,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                  if (!mobilePlayer)
                    Positioned(
                      right: 10,
                      bottom: 80,
                      child: SafeArea(
                        child: showMuteButton
                            ? _MinimalButton(
                                storageKey: 'search_mute_button_normal',
                                defaultOffset: const Offset(10, 80),
                                icon: _muted
                                    ? Icons.volume_off
                                    : Icons.volume_up,
                                onTap: _toggleMute,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                  if (widget.site?.kind != SiteKind.live)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      // 同上：独立重绘图层。
                      child: SafeArea(
                        child: RepaintBoundary(
                          child: FeedProgressBar(
                            slider: _slider,
                            curTime: _curTime,
                            totalTime: _totalTime,
                            onChanged: _onSeekPreview,
                            onChangeStart: (_) {
                              _seeking = true;
                            },
                            onChangeEnd: (v) {
                              // ignore: unawaited_futures
                              _onSeekCommit(v);
                            },
                          ),
                        ),
                      ),
                    ),
                  // 长按 3 倍速提示（左上角，淡）
                  if (_speedBoostActive)
                    Positioned(
                      left: 16,
                      top: immersive ? 56 : 66,
                      child: SafeArea(
                        child: IgnorePointer(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '3倍速播放中',
                              style: TextStyle(
                                color: Color(0x99FFFFFF),
                                fontSize: 11,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openPlayerSettings() {
    final detail = _detailCache[_index];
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
        if (mounted) _playIndex(_index, resumeFrom: resume);
      },
    );
  }

  Future<void> _maybeAutoLowerQuality() async {
    if (!mounted || _stallLowering || _stallLoweredForItem) return;
    final enabled =
        _settings?.autoLowerOnStall ??
        context.read<AppSettings>().autoLowerOnStall;
    if (!enabled) return;
    final detail = _detailCache[_index];
    if (detail == null || detail.streams.length < 2) return;
    final heights = detail.streams
        .map((s) => s.height)
        .where((h) => h > 0)
        .toSet();
    if (heights.length < 2) return;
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
      if (mounted) await _playIndex(_index, resumeFrom: resume);
    } finally {
      _stallLowering = false;
    }
  }

  void _prunePageState(int currentIndex) {
    final lastFuturePage = currentIndex + _preloadSlotCount + 1;
    _detailCache.removeWhere(
      (index, _) => index < currentIndex - 1 || index > lastFuturePage,
    );
    _retried.removeWhere(
      (index) => index < currentIndex - 1 || index > lastFuturePage,
    );
  }
}

/// 极简按钮：半透明图标，无背景，支持长按拖动
class _MinimalButton extends StatefulWidget {
  const _MinimalButton({
    required this.storageKey,
    required this.defaultOffset,
    required this.icon,
    required this.onTap,
    this.iconAlpha = 0.5,
    this.showShadow = true,
    this.iconSize = 28,
    this.numeral,
  });

  final String storageKey;
  final Offset defaultOffset;

  /// 图标尺寸（默认 28；快进按钮传 84 ≈ 3 倍）。
  final double iconSize;

  /// 非空时渲染「数字 + 双三角」的自绘快进图标（Material 无 forward_45），
  /// 数字显示 [numeral]，三角形用 [icon]。
  final String? numeral;
  final IconData icon;
  final VoidCallback onTap;
  final double iconAlpha;
  final bool showShadow;

  @override
  State<_MinimalButton> createState() => _MinimalButtonState();
}

class _MinimalButtonState extends State<_MinimalButton> {
  Offset? _savedOffset;
  bool _isDragging = false;
  Offset _currentDragOffset = Offset.zero;
  Offset _dragStartOffset = Offset.zero;

  @override
  void initState() {
    super.initState();
    _loadOffset();
  }

  Future<void> _loadOffset() async {
    final prefs = await SharedPreferences.getInstance();
    final x = prefs.getDouble('${widget.storageKey}_offset_x');
    final y = prefs.getDouble('${widget.storageKey}_offset_y');
    if (x != null && y != null && mounted) {
      setState(() {
        _savedOffset = Offset(x, y);
      });
    }
  }

  Future<void> _saveOffset(Offset offset) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('${widget.storageKey}_offset_x', offset.dx);
    await prefs.setDouble('${widget.storageKey}_offset_y', offset.dy);
  }

  @override
  Widget build(BuildContext context) {
    final displayOffset = _isDragging
        ? _currentDragOffset
        : (_savedOffset ?? Offset.zero);

    return Transform.translate(
      offset: displayOffset,
      child: GestureDetector(
        onTap: _isDragging ? null : widget.onTap,
        onLongPressStart: (details) {
          setState(() {
            _isDragging = true;
            _dragStartOffset = _savedOffset ?? Offset.zero;
            _currentDragOffset = _dragStartOffset;
          });
        },
        onLongPressMoveUpdate: (details) {
          if (!_isDragging) return;
          setState(() {
            _currentDragOffset = _dragStartOffset + details.offsetFromOrigin;
            final size = MediaQuery.of(context).size;
            final padding = MediaQuery.of(context).padding;
            _currentDragOffset = Offset(
              _currentDragOffset.dx.clamp(
                -widget.defaultOffset.dx,
                size.width - widget.defaultOffset.dx - 40 - padding.right,
              ),
              _currentDragOffset.dy.clamp(
                -widget.defaultOffset.dy,
                size.height - widget.defaultOffset.dy - 40 - padding.bottom,
              ),
            );
          });
        },
        onLongPressEnd: (details) {
          setState(() {
            _savedOffset = _currentDragOffset;
            _isDragging = false;
          });
          _saveOffset(_currentDragOffset);
        },
        onLongPressCancel: () {
          // 手势被抢断(来电横幅等)时不会触发 onLongPressEnd:不复位
          // _isDragging 会让按钮永久点不动、缩放卡在 1.2 倍。
          if (!_isDragging) return;
          setState(() => _isDragging = false);
        },
        child: AnimatedScale(
          scale: _isDragging ? 1.2 : 1.0,
          duration: const Duration(milliseconds: 150),
          child: widget.numeral != null
              ? Forward45Icon(
                  size: widget.iconSize,
                  color: _isDragging
                      ? Colors.white.withValues(alpha: 0.9)
                      : Colors.white.withValues(alpha: widget.iconAlpha),
                  shadows: widget.showShadow
                      ? const [Shadow(color: Colors.black45, blurRadius: 4)]
                      : null,
                )
              : Icon(
                  widget.icon,
                  color: _isDragging
                      ? Colors.white.withValues(alpha: 0.9)
                      : Colors.white.withValues(alpha: widget.iconAlpha),
                  size: widget.iconSize,
                  shadows: widget.showShadow
                      ? const [Shadow(color: Colors.black45, blurRadius: 4)]
                      : null,
                ),
        ),
      ),
    );
  }
}
