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
      await browser.loadUrl(widget.url);
      if (!mounted) return;
      setState(() {});
      poll = Timer.periodic(const Duration(milliseconds: 500), (timer) {
        if (!playing && timer.tick > 40 && !paused) {
          _fail('网页播放超时');
        } else {
          syncVideo();
        }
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
      final ready = await browser.executeScript('''
        (() => {
          const v = document.querySelector('video');
          if (!v) return false;
          v.muted = ${widget.muted};
          if ($paused) v.pause();
          else if (v.paused) v.play().catch(() => {});
          if (v.videoWidth) {
            v.style.cssText = 'position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;object-fit:contain!important;z-index:2147483647!important;background:black';
          }
          return !v.paused && v.readyState >= 2 && v.videoWidth > 0;
        })()
      ''');
      if (mounted && ready == true && !playing && !failed) {
        playing = true;
        widget.onPlaying();
      }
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
    return DesktopVideo(child: IgnorePointer(child: Webview(browser)));
  }
}
