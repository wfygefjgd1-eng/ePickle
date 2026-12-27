import 'windows_web_video.dart';
import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../utils/http_headers.dart';

/// Flutter owns the cover and controls. Native WebViews report the first
/// playable frame with a per-view token so a late room cannot reveal the next.
class StripchatLiveView extends StatefulWidget {
  const StripchatLiveView({
    super.key,
    required this.roomUrl,
    required this.muted,
    this.stripchatMode = true,
    this.retrySource,
    this.coverUrl,
    this.onPlaying,
    this.onFailure,
  });

  final String roomUrl;
  final bool muted;
  final bool stripchatMode;
  final VoidCallback? retrySource;
  final String? coverUrl;
  final VoidCallback? onPlaying;
  final ValueChanged<String>? onFailure;

  @override
  State<StripchatLiveView> createState() => _StripchatLiveViewState();

  static int _nextId = 0;
  static final _views = <int, _StripchatLiveViewState>{};

  static const _control = MethodChannel('epickle/stripchat_live_control');

  static void _ignorePlatformError(Object _) {}

  // One channel is shared by successive platform views. Scope every event,
  // including skip and failure, to the view that emitted it.
  static Future<void> _handle(MethodCall call) async {
    final args = call.arguments;
    final id = args is Map ? args['id'] : args;
    if (id is! int) return;
    final state = _views[id];
    if (state == null || !state.mounted || state._failed) return;
    switch (call.method) {
      case 'onVideoPlaying':
        if (!state._playing) state._reveal();
      case 'skip':
        if (!state._playing) state.widget.onFailure?.call('直播连接超时');
      case 'onLiveFailed':
        final reason = args is Map ? args['message'] : null;
        state._fail(reason is String ? reason : '直播暂时不可用');
    }
  }

  static Future<void> setMuted(bool muted) async {
    if (Platform.isWindows) {
      for (final view in _views.values.toList()) {
        await view.webKey.currentState?.syncVideo(pause: null);
      }
      return;
    }
    try {
      await _control.invokeMethod<void>('setMuted', muted);
    } on PlatformException catch (error) {
      _ignorePlatformError(error);
    } on MissingPluginException catch (error) {
      _ignorePlatformError(error);
    }
  }

  static Future<void> kickPlayback() async {
    if (Platform.isWindows) {
      for (final view in _views.values.toList()) {
        await view.webKey.currentState?.syncVideo();
      }
      return;
    }
    try {
      await _control.invokeMethod<void>('kickPlayback');
    } on PlatformException catch (error) {
      _ignorePlatformError(error);
    } on MissingPluginException catch (error) {
      _ignorePlatformError(error);
    }
  }

  static Future<void> pauseLive() async {
    if (Platform.isWindows) {
      for (final view in _views.values.toList()) {
        await view.webKey.currentState?.syncVideo(pause: true);
      }
      return;
    }
    try {
      await _control.invokeMethod<void>('pauseLive');
    } on PlatformException catch (error) {
      _ignorePlatformError(error);
    } on MissingPluginException catch (error) {
      _ignorePlatformError(error);
    }
  }

  static Future<void> resumeLive() async {
    if (Platform.isWindows) {
      for (final view in _views.values.toList()) {
        await view.webKey.currentState?.syncVideo(pause: false);
      }
      return;
    }
    try {
      await _control.invokeMethod<void>('resumeLive');
    } on PlatformException catch (error) {
      _ignorePlatformError(error);
    } on MissingPluginException catch (error) {
      _ignorePlatformError(error);
    }
  }
}

class _StripchatLiveViewState extends State<StripchatLiveView> {
  late int _id;
  late GlobalKey<WindowsWebVideoState> webKey;
  bool _playing = false;
  bool _failed = false;

  bool openPage = false;
  void _register() {
    openPage = false;
    webKey = GlobalKey<WindowsWebVideoState>();
    _id = ++StripchatLiveView._nextId;
    _playing = false;
    _failed = false;
    StripchatLiveView._views[_id] = this;
    StripchatLiveView._control.setMethodCallHandler(StripchatLiveView._handle);
  }

  void _reveal() {
    setState(() => _playing = true);
    widget.onPlaying?.call();
  }

  void _fail(String message) {
    setState(() {
      _failed = true;
      _playing = false;
    });
    widget.onFailure?.call(message);
  }

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(StripchatLiveView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.roomUrl != oldWidget.roomUrl ||
        widget.stripchatMode != oldWidget.stripchatMode) {
      StripchatLiveView._views.remove(_id);
      _register();
    }
  }

  @override
  void dispose() {
    StripchatLiveView._views.remove(_id);
    if (StripchatLiveView._views.isEmpty) {
      StripchatLiveView._control.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isWindows) {
      if (!widget.stripchatMode && !openPage) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '未能获取可直接播放的视频源',
                style: TextStyle(color: Colors.white),
              ),
              const SizedBox(height: 12),
              if (widget.retrySource != null)
                FilledButton(
                  onPressed: widget.retrySource,
                  child: const Text('重试解析'),
                ),
              TextButton(
                onPressed: () => setState(() => openPage = true),
                child: const Text('在应用内打开原网页'),
              ),
            ],
          ),
        );
      }
      return WindowsWebVideo(
        key: webKey,
        url: widget.roomUrl,
        muted: widget.muted,
        onPlaying: _reveal,
        onFailure: _fail,
      );
    }
    const viewType = 'epickle/stripchat_live';
    final params = <String, dynamic>{
      'url': widget.roomUrl,
      'muted': widget.muted,
      'stripchatMode': widget.stripchatMode,
      'playbackId': _id,
    };
    final surface = Platform.isIOS
        ? UiKitView(
            key: ValueKey(_id),
            viewType: viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: params,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : AndroidView(
            key: ValueKey(_id),
            viewType: viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: params,
            creationParamsCodec: const StandardMessageCodec(),
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          );
    if (!widget.stripchatMode) return surface;
    return Stack(
      fit: StackFit.expand,
      children: [
        surface,
        AnimatedSwitcher(
          key: ValueKey('cover_$_id'),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 140),
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          child: _playing
              ? null
              : LiveRoomCover(
                  key: ValueKey((_id, _failed)),
                  url: widget.coverUrl,
                  buffering: !_failed,
                ),
        ),
      ],
    );
  }
}

/// Reuse the directory's cached thumbnail until the stream is actually ready.
class LiveRoomCover extends StatefulWidget {
  const LiveRoomCover({super.key, this.url, this.buffering = false});
  final String? url;
  final bool buffering;

  @override
  State<LiveRoomCover> createState() => _LiveRoomCoverState();
}

class _LiveRoomCoverState extends State<LiveRoomCover> {
  Timer? _delay;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    // Offscreen neighbours only need their image. Create a timer solely for
    // the active platform view, and stop it when playback fails or begins.
    if (!widget.buffering) return;
    _delay = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.url;
    final grid = context.select<AppSettings?, bool>(
      (s) => s?.appearance.videos == VideoLayout.grid,
    );
    return IgnorePointer(
      child: ColoredBox(
        color: const Color(0xFF191B20),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const Center(
              child: Icon(
                Icons.live_tv_rounded,
                color: Colors.white38,
                size: 36,
              ),
            ),
            if (url != null && url.isNotEmpty)
              CachedNetworkImage(
                imageUrl: url,
                httpHeaders: AppHttpHeaders.forMediaUrl(url),
                memCacheWidth: grid ? 400 : 260,
                fit: BoxFit.cover,
                fadeInDuration: Duration.zero,
                fadeOutDuration: Duration.zero,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            const ColoredBox(color: Color(0x44000000)),
            if (_slow)
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: LinearProgressIndicator(
                    semanticsLabel: '直播缓冲中',
                    minHeight: 2,
                    color: Colors.white70,
                    backgroundColor: Colors.white12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
