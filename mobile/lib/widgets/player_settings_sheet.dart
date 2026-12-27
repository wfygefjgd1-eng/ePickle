library;

import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoSlidingSegmentedControl, CupertinoSwitch;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../screens/hidden_sites_page.dart';
import '../screens/saved_videos_page.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/layout_settings.dart';
import '../services/translator.dart';
import '../services/watch_history.dart';
import '../utils/privacy_wipe.dart';

part 'player_settings_part_appearance.dart';
part 'player_settings_part_components.dart';
part 'player_settings_part_dialogs.dart';
part 'player_settings_part_skip_intro.dart';
part 'player_settings_part_privacy.dart';

Future<void> showPlayerSettingsSheet(
  BuildContext context, {
  RouteAware? player,
  VoidCallback? onQualityChanged,
  List<int>? qualityHeights,
}) async {
  final options = <int>{
    0,
    ...(qualityHeights ?? const [360, 480, 720, 1080]),
  }.toList()..sort();
  // A modal sits between two PageRoutes, so the PageRoute observer cannot
  // pause the old player. Keep it paused until the whole sheet is dismissed,
  // including when more than one saved video is opened in succession.
  var covered = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _SettingsSheet(
      options: options,
      onQualityChanged: onQualityChanged,
      inPlayer: onQualityChanged != null || qualityHeights != null,
      onOpenPlayer: () {
        if (covered || !context.mounted) return;
        covered = true;
        player?.didPushNext();
      },
    ),
  );
  if (covered && context.mounted) player?.didPopNext();
}

enum _Section {
  appearance('外观与布局', Icons.palette_rounded, Color(0xFF7256D8)),
  platforms('平台', Icons.grid_view_rounded, Color(0xFF0076E9)),
  playback('播放', Icons.play_arrow_rounded, Color(0xFFEC455F)),
  privacy('隐私', Icons.lock_rounded, Color(0xFF148778));

  const _Section(this.title, this.icon, this.tint);

  final String title;
  final IconData icon;
  final Color tint;
}

class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet({
    required this.onOpenPlayer,
    required this.options,
    required this.onQualityChanged,
    required this.inPlayer,
  });

  final VoidCallback onOpenPlayer;
  final List<int> options;
  final VoidCallback? onQualityChanged;
  final bool inPlayer;

  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  // Expansion belongs to this visit only. Preferences stay in their own stores.
  final _controllers = {
    for (final section in _Section.values) section: ExpansibleController(),
  };
  _Section? _open;

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onExpansion(_Section section, bool expanded) {
    FocusScope.of(context).unfocus();
    if (expanded) {
      final previous = _open;
      setState(() => _open = section);
      if (previous != section) _controllers[previous]?.collapse();
    } else if (_open == section) {
      setState(() => _open = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wiping = context.select<WatchHistory?, bool>(
      (history) => history?.wiping ?? false,
    );
    if (wiping) {
      // Do not let a preference change race the full reset.
      return const PopScope(
        canPop: false,
        child: Material(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.all(32),
              child: SizedBox(
                width: double.infinity,
                child: Text('正在清除本地数据…', textAlign: TextAlign.center),
              ),
            ),
          ),
        ),
      );
    }
    final settings = context.watch<AppSettings>();
    final layout = context.watch<LayoutSettings>();
    final appearance = settings.appearance;
    final quality = settings.qualityCap == 0
        ? '自动画质'
        : '${settings.qualityCap}p';
    final summaries = {
      _Section.appearance:
          '${appearance.tone.label} · ${appearance.preset?.label ?? '自定义布局'}',
      _Section.platforms:
          '${layout.enabledVideoSites.length} 个点播 · ${layout.enabledLiveSites.length} 个直播',
      _Section.playback: '$quality · ${settings.skipIntro ? '跳过片头' : '保留片头'}',
      _Section.privacy: '历史记录与喜欢',
    };
    final sections = [
      if (widget.inPlayer) _Section.playback,
      _Section.appearance,
      _Section.platforms,
      if (!widget.inPlayer) _Section.playback,
      _Section.privacy,
    ];
    Widget controls(_Section section) => switch (section) {
      _Section.appearance => _AppearanceControls(settings),
      _Section.platforms => _platformControls(context, layout, settings),
      _Section.playback => _playbackControls(
        context,
        settings,
        widget.options,
        widget.onQualityChanged,
      ),
      _Section.privacy => _PrivacyControls(onOpenPlayer: widget.onOpenPlayer),
    };
    final content = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final section in sections)
            _SettingsCard(
              key: ValueKey(section),
              section: section,
              summary: summaries[section]!,
              controller: _controllers[section]!,
              onExpansionChanged: (value) => _onExpansion(section, value),
              builder: (_) => controls(section),
            ),
          const SizedBox(height: 6),
          const _AppVersionLabel(),
        ],
      ),
    );
    final insets = MediaQuery.viewInsetsOf(context);
    return Padding(
      padding: EdgeInsets.only(bottom: insets.bottom),
      child: LayoutBuilder(
        builder: (context, bounds) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: bounds.maxHeight * .96),
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (bounds.maxHeight > 120)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.outline.withValues(alpha: .36),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                if (bounds.maxHeight >= 52)
                  _SettingsHeader(onCollapse: _controllers[_open]?.collapse),
                Flexible(child: content),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _platformControls(
  BuildContext sheet,
  LayoutSettings layout,
  AppSettings settings,
) {
  final colors = Theme.of(sheet).colorScheme;
  final isIOS =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.windows;
  return _SettingsRows(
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
  final isIOS =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.windows;
  return _SettingsRows(
    children: [
      _GroupExpansion(
        title: '画质',
        subtitle: Text(
          settings.qualityCap == 0 ? '自动' : '${settings.qualityCap}p',
        ),
        children: [
          for (final h in options)
            ListTile(
              title: Text(h == 0 ? (defaultTargetPlatform == TargetPlatform.windows ? '自动（优先最高画质）' : '自动（优先 720p 及以下）') : '${h}p'),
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
      if (defaultTargetPlatform != TargetPlatform.windows) _Toggle(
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
          ],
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
