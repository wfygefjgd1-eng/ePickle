import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:provider/provider.dart';

import '../models/video_item.dart';
import '../services/watch_history.dart';

bool get mobilePlayer =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

double _likeBottom(bool immersive) => immersive ? 82 : 146;
double _likeRight(bool immersive) => immersive ? 24 : (mobilePlayer ? 21 : 12);

class MobileMuteButton extends StatelessWidget {
  const MobileMuteButton({
    super.key,
    required this.muted,
    required this.onPressed,
    required this.immersive,
  });
  final bool muted;
  final bool immersive;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Positioned(
    right: _likeRight(immersive) - 15,
    bottom: _likeBottom(immersive) + 54 + 6,
    child: SafeArea(
      top: false,
      left: false,
      child: IconButton(
        key: const ValueKey('player_mute'),
        tooltip: muted ? '取消静音' : '静音',
        padding: EdgeInsets.zero,
        iconSize: 84,
        color: Colors.white54,
        icon: Icon(muted ? Icons.volume_off_rounded : Icons.volume_up_rounded),
        onPressed: onPressed,
      ),
    ),
  );
}

class VideoLikeButton extends StatefulWidget {
  const VideoLikeButton({
    super.key,
    required this.item,
    required this.siteId,
    required this.immersive,
  });

  final VideoItem item;
  final String? siteId;
  final bool immersive;

  static const activeColor = Color(0xFFFF375F);

  @override
  State<VideoLikeButton> createState() => _VideoLikeButtonState();
}

class _VideoLikeButtonState extends State<VideoLikeButton> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<WatchHistory>().load());
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final siteId = widget.siteId;
    final liked = context.select<WatchHistory, bool>(
      (history) => history.isLiked(item, siteId: siteId),
    );
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return Positioned(
      right: _likeRight(widget.immersive),
      bottom: _likeBottom(widget.immersive),
      child: SafeArea(
        top: false,
        left: false,
        child: Semantics(
          toggled: liked,
          child: IconButton(
            key: const ValueKey('video_like'),
            tooltip: liked ? '取消喜欢' : '喜欢',
            style: IconButton.styleFrom(
              fixedSize: const Size.square(54),
              foregroundColor: Colors.white,
              padding: EdgeInsets.zero,
            ),
            onPressed: () => unawaited(
              context.read<WatchHistory>().toggleLike(item, siteId: siteId),
            ),
            icon: AnimatedSwitcher(
              // Swiping to another item must never animate the previous heart.
              key: ValueKey(SavedVideo.keyFor(item, siteId)),
              duration: reducedMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 170),
              switchInCurve: Curves.easeOutBack,
              transitionBuilder: (child, animation) =>
                  ScaleTransition(scale: animation, child: child),
              child: Icon(
                liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                key: ValueKey(liked),
                size: 31,
                color: liked
                    ? VideoLikeButton.activeColor
                    : const Color(0x99FFFFFF),
                shadows: const [
                  Shadow(color: Color(0x66000000), blurRadius: 5),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
