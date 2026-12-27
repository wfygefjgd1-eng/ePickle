import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Windows owns its native player so that stream selection, error delivery and
/// throughput measurements all refer to the same decoder.
class WindowsPlayer extends VideoPlayerPlatform {
  static void install() {
    MediaKit.ensureInitialized();
    VideoPlayerPlatform.instance = WindowsPlayer();
  }

  final _sessions = <int, _Session>{};
  int _nextId = 0;

  static String formatRate(double? bytes) {
    if (bytes == null || !bytes.isFinite || bytes < 0) return '—';
    return bytes >= 1000000
        ? '${(bytes / 1000000).toStringAsFixed(2)} MB/s'
        : '${(bytes / 1000).round()} KB/s';
  }

  static Future<String> status(String source) async {
    final backend = VideoPlayerPlatform.instance;
    if (backend is! WindowsPlayer) return '';
    for (final session in backend._sessions.values.toList().reversed) {
      if (session.url != source) continue;
      final player = session.player;
      final params = player.state.videoParams;
      final size = params.dw == null || params.dh == null
          ? ''
          : '${params.dw}×${params.dh}  ·  ';
      double? rate;
      try {
        final native = player.platform as NativePlayer;
        for (final key in [
          'demuxer-cache-state/raw-input-rate',
          'cache-speed',
        ]) {
          try {
            rate = double.tryParse(await native.getProperty(key));
          } catch (_) {
            continue;
          }
          if (rate != null && rate >= 0) break;
        }
      } catch (_) {
        // A player can be released while this sample is in flight.
      }
      return '$size${formatRate(rate)}';
    }
    return '';
  }

  @override
  Future<void> init() async {
    for (final playerId in _sessions.keys.toList()) {
      await dispose(playerId);
    }
  }

  @override
  Future<int> create(DataSource dataSource) async {
    final playerId = ++_nextId;
    final session = _Session(dataSource.uri!);
    _sessions[playerId] = session;
    // Deliver failures through the stream even when opening the URL fails
    // before video_player has attached its listener.
    unawaited(session.open(dataSource.httpHeaders));
    return playerId;
  }

  @override
  Future<void> dispose(int playerId) async =>
      _sessions.remove(playerId)?.close();
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      _sessions[playerId]!.events.stream;
  @override
  Widget buildView(int playerId) => Video(
    controller: _sessions[playerId]!.controller,
    key: ValueKey(playerId),
    controls: NoVideoControls,
    wakelock: false,
    pauseUponEnteringBackgroundMode: false,
    resumeUponEnteringForegroundMode: false,
  );
  @override
  Future<void> play(int playerId) async => _sessions[playerId]?.player.play();
  @override
  Future<void> pause(int playerId) async => _sessions[playerId]?.player.pause();
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      _sessions[playerId]?.player.setVolume(volume * 100);
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _sessions[playerId]?.player.setRate(speed);
  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      _sessions[playerId]?.player.seek(position);
  @override
  Future<Duration> getPosition(int playerId) async =>
      _sessions[playerId]?.player.state.position ?? Duration.zero;
  @override
  Future<void> setLooping(int playerId, bool looping) async =>
      _sessions[playerId]?.player.setPlaylistMode(
        looping ? PlaylistMode.single : PlaylistMode.none,
      );
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}

class _Session {
  _Session(this.url) {
    controller = VideoController(player);
  }
  final String url;
  final player = Player(
    configuration: const PlayerConfiguration(bufferSize: 12 * 1024 * 1024),
  );
  late final VideoController controller;
  final events = StreamController<VideoEvent>();
  final subscriptions = <StreamSubscription<dynamic>>[];
  bool closed = false;
  bool initialized = false;
  Timer? liveWait;

  void initialize({bool live = false}) {
    if (initialized || closed) return;
    final params = player.state.videoParams;
    final w = params.dw ?? 0, h = params.dh ?? 0;
    if (w <= 0 || h <= 0) return;
    if (!live && player.state.duration <= Duration.zero) {
      // A live playlist may never advertise an end time.
      liveWait ??= Timer(
        const Duration(milliseconds: 750),
        () => initialize(live: true),
      );
      return;
    }
    initialized = true;
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: Size(w.toDouble(), h.toDouble()),
        duration: player.state.duration,
      ),
    );
  }

  Future<void> open(Map<String, String> headers) async {
    try {
      final streams = player.stream;
      subscriptions.addAll([
        streams.videoParams.listen((_) => initialize()),
        streams.duration.listen((_) => initialize()),
        streams.error.listen((message) {
          if (!closed &&
              !initialized &&
              RegExp(
                'failed to open|loading failed|no video|unrecognized file format',
                caseSensitive: false,
              ).hasMatch(message)) {
            events.addError(
              PlatformException(code: 'source', message: '视频源不可用'),
            );
          }
        }),
        streams.completed.listen((done) {
          if (initialized && done) {
            events.add(VideoEvent(eventType: VideoEventType.completed));
          }
        }),
        streams.playing.listen((value) {
          if (initialized) {
            events.add(
              VideoEvent(
                eventType: VideoEventType.isPlayingStateUpdate,
                isPlaying: value,
              ),
            );
          }
        }),
        streams.buffering.listen((value) {
          if (initialized) {
            events.add(
              VideoEvent(
                eventType: value
                    ? VideoEventType.bufferingStart
                    : VideoEventType.bufferingEnd,
              ),
            );
          }
        }),
        streams.buffer.listen((end) {
          if (initialized) {
            events.add(
              VideoEvent(
                eventType: VideoEventType.bufferingUpdate,
                buffered: [DurationRange(Duration.zero, end)],
              ),
            );
          }
        }),
      ]);
      final native = player.platform as NativePlayer;
      try {
        await native.setProperty('hls-bitrate', 'max');
      } catch (_) {}
      if (!closed) {
        await player.open(Media(url, httpHeaders: headers), play: false);
      }
    } catch (e) {
      if (!closed) {
        events.addError(PlatformException(code: 'open', message: '无法打开视频源'));
      }
    }
  }

  Future<void> close() async {
    closed = true;
    liveWait?.cancel();
    await Future.wait(subscriptions.map((s) => s.cancel()));
    await events.close();
    await player.dispose();
  }
}
