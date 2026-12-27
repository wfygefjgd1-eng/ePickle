// Windows-only release check. Uses a local silent video and no external sites.
import 'dart:async';
import 'dart:io';
import 'package:epickle/utils/http_headers.dart';

import 'package:epickle/widgets/windows_web_video.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:epickle/services/windows_player.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  WindowsPlayer.install();
  final report = File('playback-check.txt');
  void log(String text) =>
      report.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
  try {
    final video = File('tool/portrait.mp4').absolute;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final uri = 'http://127.0.0.1:${server.port}/';
    server.listen((req) async {
      final res = req.response;
      if (req.uri.path != '/') {
        final path = req.uri.path;
        final ref = req.headers.value('referer');
        log('GET $path; page header: ${ref == uri}');
        if (ref != uri) {
          res.statusCode = 403;
        } else if (path == '/stream.m3u8') {
          res.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          res.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:3.0,\nclip.ts\n#EXT-X-ENDLIST\n',
          );
        } else if (path == '/clip.ts' || path == '/clip.mp4') {
          final ts = path.endsWith('.ts');
          final bytes = await (ts ? File('tool/clip.ts') : video).readAsBytes();
          res.headers.contentType = ContentType('video', ts ? 'mp2t' : 'mp4');
          res.contentLength = bytes.length;
          res.add(bytes);
        } else {
          res.statusCode = 404;
        }
        await res.close();
        return;
      }
      res.headers.contentType = ContentType.html;
      res.write('''<!doctype html><html><body>
        <video style="display:none"></video>
        <button id="start" onclick="startPlayer()">Play local clip</button>
        <script>
        function startPlayer() {
          const canvas=document.createElement('canvas');
          canvas.width=180;canvas.height=320;
          const ctx=canvas.getContext('2d');
          setInterval(()=>{ ctx.fillStyle = Date.now()%1000<500?'red':'blue';ctx.fillRect(0,0,180,320); },50);
          const v=document.createElement('video');
          v.muted=true; v.autoplay=true; v.srcObject=canvas.captureStream(20);
          document.body.appendChild(v);
        }
        </script></body></html>''');
      await res.close();
    });
    for (final path in ['clip.mp4', 'stream.m3u8']) {
      final target = Uri.parse('$uri$path');
      final player = VideoPlayerController.networkUrl(
        target,
        httpHeaders: AppHttpHeaders.forMediaUrl(
          target.toString(),
          pageUrl: uri,
        ),
      );
      runApp(MaterialApp(home: Scaffold(body: VideoPlayer(player))));
      await player.initialize().timeout(const Duration(seconds: 20));
      if (player.value.size != const Size(180, 320)) {
        throw StateError('Invalid video dimensions: ${player.value.size}');
      }
      await player.play();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if ((await player.position ?? Duration.zero) <= Duration.zero) {
        throw StateError('Playback did not advance');
      }
      log("Decoder: ${await WindowsPlayer.status(target.toString())}");
      log('Native $path playing: 180x320');
      runApp(const SizedBox.shrink());
      await WidgetsBinding.instance.endOfFrame;
      await player.dispose();
    }
    final key = GlobalKey<WindowsWebVideoState>();
    final ready = Completer<void>();
    runApp(
      MaterialApp(
        home: Scaffold(
          body: WindowsWebVideo(
            key: key,
            url: uri,
            muted: true,
            onPlaying: () {
              if (!ready.isCompleted) ready.complete();
            },
            onFailure: (s) {
              log(s);
              exit(2);
            },
          ),
        ),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
    final controller = key.currentState!.browser;
    await controller.ready.timeout(const Duration(seconds: 15));
    for (int i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (await controller.executeScript(
            "!!document.getElementById('start')",
          ) ==
          true) {
        break;
      }
    }
    if (ready.isCompleted) {
      throw StateError('Hidden video incorrectly reported playback');
    }
    await controller.executeScript("document.getElementById('start').click()");
    await ready.future.timeout(const Duration(seconds: 15));
    log(
      'WebView2: user-initiated delayed portrait stream selected over hidden video',
    );
    await key.currentState!.syncVideo(pause: true);
    await Future<void>.delayed(const Duration(seconds: 1));
    if (await controller.executeScript(
          "document.querySelectorAll('video')[1].paused",
        ) !=
        true) {
      throw StateError('Pause failed');
    }
    log('WebView2 pause OK');
    exit(0);
  } catch (e, st) {
    log('$e\n$st');
    exit(1);
  }
}
