import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/layout_settings.dart';
import '../services/translator.dart';
import '../services/watch_history.dart';
import '../widgets/video_like_button.dart';
import 'saved_video_player.dart';

/// The same entries are available from Home and the privacy section. Keep
/// the originating route mounted while playing, including a settings sheet.
class SavedVideosPage extends StatefulWidget {
  const SavedVideosPage({super.key, required this.likes});

  final bool likes;

  @override
  State<SavedVideosPage> createState() => _SavedVideosPageState();
}

class _SavedVideosPageState extends State<SavedVideosPage> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<WatchHistory>().load());
  }

  @override
  Widget build(BuildContext context) {
    final history = context.watch<WatchHistory>();
    final entries = widget.likes ? history.likes : history.items;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.likes ? '喜欢' : '历史记录'),
        centerTitle: true,
        leading: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back_ios_new_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        top: false,
        child: !history.ready
            ? const Center(child: CircularProgressIndicator.adaptive())
            : entries.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.likes
                          ? Icons.favorite_border_rounded
                          : Icons.history_rounded,
                      color: colors.outline,
                      size: 42,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.likes ? '点按爱心，喜欢的视频和直播就会出现在这里' : '暂无观看历史',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                itemCount: entries.length,
                itemBuilder: (_, index) {
                  final video = entries[index];
                  return Padding(
                    key: ValueKey(video.key),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Material(
                      color: colors.surface,
                      clipBehavior: Clip.antiAlias,
                      borderRadius: BorderRadius.circular(18),
                      child: SavedVideoTile(video: video, likes: widget.likes),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class SavedVideoTile extends StatefulWidget {
  const SavedVideoTile({
    super.key,
    required this.video,
    required this.likes,
    this.onOpenPlayer,
  });

  final SavedVideo video;
  final bool likes;
  final VoidCallback? onOpenPlayer;

  @override
  State<SavedVideoTile> createState() => _SavedVideoTileState();
}

class _SavedVideoTileState extends State<SavedVideoTile> {
  @override
  void initState() {
    super.initState();
    unawaited(_translate());
  }

  @override
  void didUpdateWidget(SavedVideoTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.key != widget.video.key ||
        oldWidget.video.item.title != widget.video.item.title) {
      unawaited(_translate());
    }
  }

  Future<void> _translate() async {
    final video = widget.video;
    final title = video.item.title;
    // Room names are account identifiers. Only translate VOD titles built
    // by the list, and reuse the player's cache and pending translations.
    if (video.isLive || !Translator.needsTranslation(title)) return;
    final translator = context.read<Translator?>();
    final history = context.read<WatchHistory>();
    if (translator == null || history.wiping) return;
    try {
      final translated = await translator.savedTitleToZh(
        title,
        isCurrent: () =>
            mounted &&
            widget.video.key == video.key &&
            widget.video.item.title == title,
      );
      await history.translateTitle(video.key, title, translated);
    } catch (_) {
      // Keep the original when offline. A later visit can try again.
    }
  }

  String _date(DateTime? value) {
    if (value == null) return '时间未知';
    final t = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}  ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  void _open() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final player = savedVideoPlayer(
      widget.video,
      context.read<LayoutSettings>(),
    );
    if (player == null) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: const Text('原平台或视频地址已失效，无法打开'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    widget.onOpenPlayer?.call();
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => player));
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final colors = Theme.of(context).colorScheme;
    const pink = VideoLikeButton.activeColor;
    return InkWell(
      onTap: _open,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    _date(video.time),
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (widget.likes)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (video.isLive)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: pink.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Text(
                          '直播',
                          style: TextStyle(
                            color: colors.brightness == Brightness.dark
                                ? const Color(0xFFFF8EA5)
                                : const Color(0xFFBB1745),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: '取消喜欢',
                    icon: const Icon(Icons.favorite_rounded, color: pink),
                    onPressed: () => unawaited(
                      context.read<WatchHistory>().toggleLike(
                        video.item,
                        siteId: video.siteId,
                      ),
                    ),
                  ),
                ],
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: colors.outline,
              ),
          ],
        ),
      ),
    );
  }
}
