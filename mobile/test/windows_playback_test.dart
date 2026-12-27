import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/windows_player.dart';
import 'package:epickle/utils/playback_helpers.dart';
import 'package:epickle/models/video_item.dart';

void main() {
  test('Windows disables lookahead and respects explicit quality', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(PlaybackHelpers.preloadSlotCount, 0);
    final d = VideoDetail(
      url: 'https://example.org',
      title: 'Sample',
      durationSec: 30,
      streams: [
        for (final h in [240, 720, 1080, 1080])
          StreamQuality(
            width: h * 2,
            height: h,
            url: 'https://example.org/$h.mp4',
          ),
      ],
    );
    expect(PlaybackHelpers.streamCandidates(d, 0).map((s) => s.height), [
      1080,
      720,
      240,
    ]);
    expect(PlaybackHelpers.streamCandidates(d, 720).first.height, 720);
  });
  test('Windows parses lazy sources and ignores preview media', () {
    final streams = windowsVideoSources(
      '<video src="/preview.mp4"><source data-src="//cdn.example.org/clip.mp4?a=b&amp;c=d" label="1080p"></video>',
      'https://example.org/',
    );
    expect(streams.single.height, 1080);
    expect(streams.single.url, 'https://cdn.example.org/clip.mp4?a=b&c=d');
  });
  test('decoder rate uses bytes and handles missing samples', () {
    expect(WindowsPlayer.formatRate(5100000), '5.10 MB/s');
    expect(WindowsPlayer.formatRate(null), '—');
    expect(WindowsPlayer.formatRate(320000), '320 KB/s');
  });
}
