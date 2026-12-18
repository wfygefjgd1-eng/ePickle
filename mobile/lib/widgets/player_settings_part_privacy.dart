part of 'player_settings_sheet.dart';

class _PrivacyControls extends StatefulWidget {
  const _PrivacyControls();

  @override
  State<_PrivacyControls> createState() => _PrivacyControlsState();
}

class _PrivacyControlsState extends State<_PrivacyControls> {
  static const _pageSize = 6;
  bool _showLikes = false;
  int _limit = _pageSize;

  @override
  void initState() {
    super.initState();
    unawaited(context.read<WatchHistory>().load());
  }

  String _date(DateTime? value) {
    if (value == null) return '时间未知';
    final t = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}  ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  void _open(SavedVideo video) {
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(video);
    }
  }

  Future<void> _wipe(WatchHistory history) async {
    final ok = await _confirm(
      context,
      '清除痕迹？',
      '将删除所有观看历史、喜欢和自定义平台，重置设置，并清除缓存、Cookie 和其他本地数据。'
          '${defaultTargetPlatform == TargetPlatform.android ? '系统可能同时重置应用权限。' : ''}'
          '此操作无法撤销。',
      '清理并退出',
    );
    if (!ok || !mounted || history.wiping) return;
    await PrivacyWipe.clearAndExit(history);
  }

  @override
  Widget build(BuildContext context) {
    final history = context.watch<WatchHistory>();
    final data = _showLikes ? history.likes : history.items;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: CupertinoSlidingSegmentedControl<bool>(
            groupValue: _showLikes,
            padding: const EdgeInsets.all(3),
            children: const {
              false: Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text('观看历史', style: TextStyle(fontSize: 14)),
              ),
              true: Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text('喜欢', style: TextStyle(fontSize: 14)),
              ),
            },
            onValueChanged: (value) {
              if (value == null || value == _showLikes) return;
              setState(() {
                _showLikes = value;
                _limit = _pageSize;
              });
            },
          ),
        ),
        if (!history.ready || data.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Text(
              !history.ready
                  ? '正在读取…'
                  : (_showLikes ? '点按视频上的爱心加入喜欢' : '暂无观看历史'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          )
        else ...[
          for (final video in data.take(_limit)) ...[
            ListTile(
              key: ValueKey(video.key),
              title: Text(
                video.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                _date(video.time),
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              onTap: () => _open(video),
              trailing: _showLikes
                  ? IconButton(
                      tooltip: '取消喜欢',
                      icon: const Icon(
                        Icons.favorite_rounded,
                        color: VideoLikeButton.activeColor,
                      ),
                      onPressed: () => unawaited(
                        history.toggleLike(video.item, siteId: video.siteId),
                      ),
                    )
                  : Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: colors.outline,
                    ),
            ),
            const Divider(indent: 16, height: 1),
          ],
          if (data.length > _limit)
            TextButton(
              onPressed: () => setState(() => _limit += _pageSize),
              child: Text('显示更多（剩余 ${data.length - _limit} 条）'),
            ),
        ],
        ListTile(
          title: Text('清除痕迹并退出', style: TextStyle(color: colors.error)),
          trailing: Icon(Icons.delete_outline, color: colors.error),
          onTap: () => _wipe(history),
        ),
      ],
    );
  }
}
