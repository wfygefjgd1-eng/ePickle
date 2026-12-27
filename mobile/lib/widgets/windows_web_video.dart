import '../utils/http_headers.dart';
import 'playback_surface.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';

class WindowsWebVideo extends StatefulWidget {
  const WindowsWebVideo({
    super.key,
    required this.url,
    required this.muted,
    required this.onPlaying,
    required this.onFailure,
  });
  final String url;
  final bool muted;
  final VoidCallback onPlaying;
  final ValueChanged<String> onFailure;

  @override
  State<WindowsWebVideo> createState() => WindowsWebVideoState();
}

class WindowsWebVideoState extends State<WindowsWebVideo> {
  final browser = WebviewController();
  Timer? poll;
  bool paused = false;
  bool playing = false;
  bool busy = false;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      await browser.initialize();
      if (!mounted) return;
      await browser.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await browser.setUserAgent(
        AppHttpHeaders.browserFor(widget.url)['User-Agent']!,
      );
      await browser.loadUrl(widget.url);
      if (!mounted) return;
      setState(() {});
      // Keep the page interactive while waiting for a user action or a delayed player.
      poll = Timer.periodic(const Duration(milliseconds: 500), (timer) {
        if (!playing || timer.tick % 4 == 0) syncVideo();
      });
    } catch (_) {
      _fail('网页播放需要 Microsoft Edge WebView2');
    }
  }

  void _fail(String reason) {
    if (!mounted || failed) return;
    poll?.cancel();
    setState(() => failed = true);
    widget.onFailure(reason);
  }

  Future<void> syncVideo({bool? pause}) async {
    paused = pause ?? paused;
    if (busy || !browser.value.isInitialized) return;
    busy = true;
    try {
      final ready = await browser.executeScript(
        videoProbe(muted: widget.muted, paused: paused),
      );
      if (!mounted || failed || paused || ready is! bool || ready == playing) {
        return;
      }
      setState(() => playing = ready);
      if (playing) widget.onPlaying();
    } catch (_) {
      // A navigation can briefly invalidate the document.
    } finally {
      busy = false;
    }
  }

  @override
  void dispose() {
    poll?.cancel();
    unawaited(browser.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (failed) return const Center(child: Text('网页播放失败，请检查 WebView2 和网络'));
    if (!browser.value.isInitialized) return const SizedBox.expand();
    return DesktopVideo(child: Webview(browser));
  }
}

/// Never click page controls. Use only visible media, including accessible
/// frames. Leave cross-origin embeds interactive for the site's own player.
String videoProbe({required bool muted, required bool paused}) =>
    '''
(() => {
  const videos = [];
  function collect(doc, depth) {
    if (!doc || depth > 4) return;
    for (const video of doc.querySelectorAll('video')) {
      const rect = video.getBoundingClientRect();
      if (!rect.width || !rect.height || video.ended || video.error) continue;
      const style = doc.defaultView.getComputedStyle(video);
      if (style.visibility === 'hidden' || style.opacity === '0') continue;
      videos.push({video, area: rect.width * rect.height});
    }
    for (const frame of doc.querySelectorAll('iframe')) {
      try { collect(frame.contentDocument, depth + 1); } catch (_) {}
    }
  }
  collect(document, 0);
  if (!videos.length) return false;
  const rank = v => v.srcObject ? 3 : (!v.paused && v.videoWidth ? 2 : (v.currentSrc || v.src ? 1 : 0));
  videos.sort((a,b) => rank(b.video)-rank(a.video) || b.area - a.area);
  const v = videos[0].video;
  for (const {video} of videos) {
    video.muted = video !== v || $muted;
    if ($paused) {
      delete video.dataset.ganFit;
      if (!video.paused) video.pause();
    }
  }
  if ($paused) return false;
  if (v.paused && !v.dataset.ganFit && (v.currentSrc || v.srcObject || v.src)) {
    v.play().catch(() => {});
  }
  if (v.paused || v.readyState < 2 || !v.videoWidth) return false;
  // Do not cover a site dialog that the viewer still needs to operate.
  if (document.querySelector('dialog[open], [aria-modal="true"]')) return false;
  if (!v.dataset.ganFit) {
    v.dataset.ganFit = '1';
    v.style.cssText += ';position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;object-fit:contain!important;z-index:2147483647!important;background:black';
  }
  return true;
})()
''';
