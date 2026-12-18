part of 'player_settings_sheet.dart';

class _PrivacyControls extends StatefulWidget {
  const _PrivacyControls({required this.onOpenPlayer});
  final VoidCallback onOpenPlayer;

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
    await PrivacyWipe.clearAndExit(
      history,
      translator: context.read<Translator?>(),
    );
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
                child: Text('历史记录', style: TextStyle(fontSize: 14)),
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
                  : (_showLikes ? '点按爱心，把视频或直播加入喜欢' : '暂无观看历史'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          )
        else ...[
          for (final video in data.take(_limit)) ...[
            SavedVideoTile(
              key: ValueKey(video.key),
              video: video,
              likes: _showLikes,
              onOpenPlayer: widget.onOpenPlayer,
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
