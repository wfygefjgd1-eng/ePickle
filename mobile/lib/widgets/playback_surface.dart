import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

Widget playbackSurface(VideoPlayerController controller) {
  final video = VideoPlayer(controller);
  // On Windows media_kit's Video tracks decoded dimensions and fits the
  // current frame inside its viewport. Don't lock it to the initial ratio.
  if (defaultTargetPlatform == TargetPlatform.windows) {
    return DesktopVideo(key: ObjectKey(controller), child: video);
  }
  final ratio = controller.value.aspectRatio;
  return Center(
    child: AspectRatio(
      aspectRatio: ratio.isFinite && ratio > 0.05 ? ratio : 16 / 9,
      child: video,
    ),
  );
}

class DesktopVideo extends StatefulWidget {
  const DesktopVideo({super.key, required this.child});
  final Widget child;

  @override
  State<DesktopVideo> createState() => _DesktopVideoState();
}

class _DesktopVideoState extends State<DesktopVideo> {
  int turns = 0;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RotatedBox(quarterTurns: turns, child: widget.child),
      Positioned(
        right: 108,
        top: 8,
        child: IconButton(
          tooltip: '顺时针旋转 90°',
          padding: EdgeInsets.zero,
          iconSize: 84,
          color: Colors.white70,
          icon: const Icon(
            Icons.rotate_right_rounded,
            shadows: [Shadow(color: Colors.black54, blurRadius: 5)],
          ),
          onPressed: () => setState(() => turns = (turns + 1) % 4),
        ),
      ),
    ],
  );
}
