import 'video_like_button.dart';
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
      RotatedBox(quarterTurns: turns % 4, child: widget.child),
      Positioned(
        left: 16,
        bottom: 76,
        child: IconButton(
          tooltip: '顺时针旋转 90°',
          style: IconButton.styleFrom(
            fixedSize: const Size.square(84),
            padding: EdgeInsets.zero,
            foregroundColor: Colors.white,
            backgroundColor: const Color(0xA6212226),
            hoverColor: const Color(0x553D95FF),
            side: const BorderSide(color: Color(0x44FFFFFF)),
          ),
          icon: AnimatedRotation(
            turns: turns / 4,
            duration: const Duration(milliseconds: 180),
            child: const Icon(Icons.rotate_right_rounded, size: 40),
          ),
          onPressed: () => setState(() => turns++),
        ),
      ),
    ],
  );
}

class PlayerMuteButton extends StatelessWidget {
  const PlayerMuteButton({
    super.key,
    required this.muted,
    required this.onPressed,
    required this.immersive,
  });
  final bool muted;
  final bool immersive;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (mobilePlayer) {
      return MobileMuteButton(
        immersive: immersive,
        muted: muted,
        onPressed: onPressed,
      );
    }
    return Positioned(
      right: immersive ? 24 : 12,
      bottom: immersive ? 144 : 80,
      child: SafeArea(
        child: IconButton(
          key: const ValueKey('player_mute'),
          tooltip: muted ? '取消静音' : '静音',
          style: IconButton.styleFrom(
            fixedSize: const Size.square(54),
            padding: EdgeInsets.zero,
            foregroundColor: Colors.white,
          ),
          icon: Icon(
            muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            size: 30,
          ),
          onPressed: onPressed,
        ),
      ),
    );
  }
}
