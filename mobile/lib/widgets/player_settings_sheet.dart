library;

import 'package:flutter/cupertino.dart'
    show CupertinoSlidingSegmentedControl, CupertinoSwitch;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../screens/hidden_sites_page.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/cache_manager.dart';
import '../services/layout_settings.dart';
import '../services/watch_history.dart';
import '../utils/privacy_wipe.dart';

part 'player_settings_part_appearance.dart';
part 'player_settings_part_components.dart';
part 'player_settings_part_dialogs.dart';
part 'player_settings_part_skip_intro.dart';

Future<void> showPlayerSettingsSheet(
  BuildContext context, {
  VoidCallback? onQualityChanged,
  VoidCallback? onFastForward,
  List<int>? qualityHeights,
}) {
  final options = <int>{
    0,
    ...(qualityHeights ?? const [360, 480, 720, 1080]),
  }.toList()..sort();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (sheet) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
      child: FractionallySizedBox(
        heightFactor: .96,
        child: Material(
          color: Theme.of(sheet).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: Theme.of(
                    sheet,
                  ).colorScheme.outline.withValues(alpha: .36),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              SizedBox(
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    const Text(
                      '设置',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: TextButton(
                          onPressed: () => Navigator.pop(sheet),
                          child: const Text(
                            '完成',
                            style: TextStyle(fontSize: 16),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Consumer2<AppSettings, LayoutSettings>(
                  builder: (ctx, settings, layout, _) {
                    final inPlayer =
                        onQualityChanged != null || qualityHeights != null;
                    final playback = [
                      const _SectionLabel('播放'),
                      _playbackControls(
                        ctx,
                        settings,
                        options,
                        onQualityChanged,
                      ),
                    ];
                    return ListView(
                      padding: EdgeInsets.fromLTRB(
                        4,
                        0,
                        4,
                        20 + MediaQuery.paddingOf(ctx).bottom,
                      ),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      children: [
                        if (inPlayer) ...playback,
                        const _SectionLabel('外观与布局'),
                        _AppearanceControls(settings),
                        const _SectionLabel('平台'),
                        _platformControls(sheet, layout, settings),
                        if (!inPlayer) ...playback,
                        const _SectionLabel('隐私'),
                        _privacyControls(sheet),
                        const SizedBox(height: 18),
                        const Center(child: _AppVersionLabel()),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Widget _platformControls(
  BuildContext sheet,
  LayoutSettings layout,
  AppSettings settings,
) {
  final colors = Theme.of(sheet).colorScheme;
  final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
  return _GroupCard(
    children: [
      ListTile(
        leading: Icon(Icons.tune_rounded, color: colors.primary),
        title: const Text('管理平台'),
        subtitle: const Text('调整点播顺序、隐藏网站和默认直播'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(
          sheet,
        ).push(MaterialPageRoute(builder: (_) => const HiddenSitesPage())),
      ),
      ListTile(
        leading: Icon(Icons.add_circle_outline_rounded, color: colors.primary),
        title: const Text('添加网站'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _showAddSiteDialog(sheet, layout),
      ),
      for (final custom in layout.customSites)
        ListTile(
          leading: Icon(
            custom.kind.name == 'live' ? Icons.live_tv : Icons.movie_outlined,
          ),
          title: Text(
            custom.site.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(_customParserLabel(custom.parser)),
          trailing: IconButton(
            icon: Icon(Icons.delete_outline, color: colors.error),
            tooltip: '删除',
            onPressed: () async {
              if (!await _confirm(
                    sheet,
                    '移除 ${custom.site.name}？',
                    '移除后需要重新添加网站。',
                    '移除',
                  ) ||
                  !sheet.mounted) {
                return;
              }
              if (layout.enabledVideoSites.every(
                (site) => site.id == custom.site.id,
              )) {
                ScaffoldMessenger.of(
                  sheet,
                ).showSnackBar(const SnackBar(content: Text('至少保留一个视频站点')));
                return;
              }
              await layout.removeCustomUrl(custom.url);
            },
          ),
        ),
      _Toggle(
        label: '长按卡片更换域名',
        value: settings.manualMirrorEnabled,
        onChanged: settings.setManualMirrorEnabled,
      ),
      if (isIOS)
        ListTile(
          title: const Text('黄果短剧域名'),
          subtitle: Text(settings.huangguoDomain),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _showHuangguoDomainDialog(sheet, settings),
        ),
      ListTile(
        title: Text('一键恢复频道', style: TextStyle(color: colors.primary)),
        onTap: () async {
          if (!await _confirm(
            sheet,
            '恢复默认频道？',
            '将重置平台顺序、隐藏状态和默认直播，并移除自定义网站。',
            '恢复',
          )) {
            return;
          }
          if (!sheet.mounted) return;
          await layout.restoreDefaultLayout();
          if (!sheet.mounted) return;
          ScaffoldMessenger.of(
            sheet,
          ).showSnackBar(const SnackBar(content: Text('已恢复默认频道')));
          Navigator.pop(sheet);
        },
      ),
    ],
  );
}

Widget _playbackControls(
  BuildContext context,
  AppSettings settings,
  List<int> options,
  VoidCallback? onQualityChanged,
) {
  final colors = Theme.of(context).colorScheme;
  final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
  return _GroupCard(
    children: [
      _GroupExpansion(
        title: '画质',
        subtitle: Text(
          settings.qualityCap == 0 ? '自动' : '${settings.qualityCap}p',
        ),
        children: [
          for (final h in options)
            ListTile(
              title: Text(h == 0 ? '自动（优先 720p 及以下）' : '${h}p'),
              trailing: settings.qualityCap == h
                  ? Icon(Icons.check_rounded, color: colors.primary)
                  : null,
              onTap: () async {
                await settings.setQualityCap(h);
                if (context.mounted) onQualityChanged?.call();
              },
            ),
        ],
      ),
      _SkipIntroGroup(settings: settings),
      _Toggle(
        label: '自动横屏',
        value: settings.autoRotate,
        onChanged: settings.setAutoRotate,
      ),
      _Toggle(
        label: '卡顿自动降画质',
        subtitle: '仅调整当前视频',
        value: settings.autoLowerOnStall,
        onChanged: settings.setAutoLowerOnStall,
      ),
      _Toggle(
        label: '激进预加载（实验）',
        subtitle: '提前缓冲靠前平台的视频，加快打开速度，也会增加流量和耗电。',
        value: settings.aggressivePrewarm,
        onChanged: settings.setAggressivePrewarm,
      ),
      if (isIOS)
        _GroupExpansion(
          title: '按钮显示',
          children: [
            _Toggle(
              label: '站点页返回按钮',
              value: settings.showSiteBackButton,
              onChanged: settings.setShowSiteBackButton,
            ),
            _Toggle(
              label: '搜索页返回按钮',
              value: settings.showSearchBackButton,
              onChanged: settings.setShowSearchBackButton,
            ),
            _Toggle(
              label: '全屏按钮',
              value: settings.showFullscreenButton,
              onChanged: settings.setShowFullscreenButton,
            ),
            _Toggle(
              label: '声音按钮',
              value: settings.showMuteButton,
              onChanged: settings.setShowMuteButton,
            ),
            _Toggle(
              label: '快进 45 秒按钮',
              value: settings.showFastForwardButton,
              onChanged: settings.setShowFastForwardButton,
            ),
          ],
        ),
    ],
  );
}

Widget _privacyControls(BuildContext sheet) {
  final colors = Theme.of(sheet).colorScheme;
  return _GroupCard(
    children: [
      ListTile(
        title: Text('清除痕迹并退出', style: TextStyle(color: colors.error)),
        trailing: Icon(Icons.delete_outline, color: colors.error),
        onTap: () async {
          final ok = await _confirm(
            sheet,
            '清除痕迹？',
            '将清理所有 WebView 缓存、Cookie、观看历史和应用数据后退出。',
            '清理并退出',
          );
          if (!ok || !sheet.mounted) return;
          await sheet.read<WatchHistory>().clear();
          await CacheManager.clearAllCache();
          if (sheet.mounted) Navigator.pop(sheet);
          await PrivacyWipe.nuclearWipe();
          await PrivacyWipe.exitApp();
        },
      ),
    ],
  );
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              action,
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
        ],
      ),
    ) ??
    false;
