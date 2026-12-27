import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../screens/hidden_sites_page.dart';
import '../screens/saved_videos_page.dart';
import '../services/app_settings.dart';
import '../services/appearance.dart';
import '../services/mirror_ranker.dart';
import '../services/source_catalog.dart';
import '../utils/playback_helpers.dart';
import 'site_logo.dart';
import 'launch_reset_card.dart';

class HomePlatforms extends StatelessWidget {
  const HomePlatforms({
    super.key,
    required this.sites,
    required this.liveSites,
    required this.defaultLiveId,
    required this.appearance,
    required this.onTap,
    required this.onRemove,
    required this.onChangeMirror,
  });

  final List<SiteDef> sites;
  final List<SiteDef> liveSites;
  final String? defaultLiveId;
  final Appearance appearance;
  final ValueChanged<SiteDef> onTap;
  final ValueChanged<SiteDef> onRemove;
  final ValueChanged<SiteDef> onChangeMirror;

  static const _preview = 8;

  @override
  Widget build(BuildContext context) {
    final settings = context.read<AppSettings>();
    final showSaved = context.select<AppSettings, bool>(
      (s) => s.showSavedOnHome,
    );
    final expanded = context.select<AppSettings, bool>((s) => s.videoExpanded);
    final manual = context.select<AppSettings, bool>(
      (s) => s.manualMirrorEnabled,
    );
    final original = appearance.home == HomeLayout.original;
    final foldable =
        defaultTargetPlatform != TargetPlatform.windows &&
        sites.length > _preview;
    final visible = foldable && !expanded
        ? sites.take(_preview).toList()
        : sites;
    final colors = Theme.of(context).colorScheme;
    final margin = original ? 12.0 : 16.0;

    Widget tile(SiteDef site, {bool compact = false}) {
      final live = site.kind == SiteKind.live;
      final down = MirrorRanker.instance.isSiteDown(site);
      final content = _SiteTile(
        site: site,
        down: down,
        layout: appearance.home,
        compact: compact,
        isDefaultLive: site.id == defaultLiveId,
        onTap: () => onTap(site),
        onLongPress: manual ? () => onChangeMirror(site) : null,
      );
      if (live) return content;
      return Dismissible(
        key: ValueKey('site_${site.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          decoration: BoxDecoration(
            color: colors.error,
            borderRadius: BorderRadius.circular(16),
          ),
          child: const Icon(Icons.delete_outline, color: Colors.white),
        ),
        confirmDismiss: (_) async {
          if (sites.length < 2) {
            PlaybackHelpers.toast(context, '至少保留一个视频站点');
            return false;
          }
          return showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('移除 ${site.name}？'),
              content: Text(
                site.custom ? '移除后需要重新添加网站。' : '以后可以在设置的“管理平台”中单独恢复。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('移除', style: TextStyle(color: colors.error)),
                ),
              ],
            ),
          );
        },
        onDismissed: (_) => onRemove(site),
        child: content,
      );
    }

    Widget platforms(List<SiteDef> items) {
      if (original) {
        return Column(
          children: [
            for (final site in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: tile(site),
              ),
          ],
        );
      }
      if (appearance.home == HomeLayout.grouped) {
        return Material(
          color: colors.surface,
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(20),
          child: Column(
            children: [
              for (final site in items) ...[
                if (site != items.first) const Divider(indent: 68),
                tile(site),
              ],
            ],
          ),
        );
      }
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          const gap = 12.0;
          final minWidth = scale > 1.2 ? 210.0 * scale : 144.0;
          final columns = ((width + gap) / (minWidth + gap)).floor().clamp(
            1,
            width >= 900 ? 8 : 4,
          );
          final count = items.length.clamp(1, columns);
          final size = (width - gap * (count - 1)) / count;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final site in items)
                SizedBox(
                  width: size,
                  child: tile(site, compact: count > 1),
                ),
            ],
          );
        },
      );
    }

    void toggle(BuildContext button) {
      final scrollable = Scrollable.of(button);
      final previousMax = scrollable.position.maxScrollExtent;
      settings.setVideoExpanded(!expanded);
      if (expanded) return;
      // Reveal newly added rows when the fold button is already at the
      // bottom of the screen. Never skip past a long list of custom sites.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!scrollable.mounted ||
            !context.mounted ||
            !settings.videoExpanded) {
          return;
        }
        final scroll = scrollable.position;
        final delta = (scroll.maxScrollExtent - previousMax).clamp(
          0.0,
          scroll.viewportDimension * .6,
        );
        if (delta == 0) return;
        final target = (scroll.pixels + delta).clamp(
          0.0,
          scroll.maxScrollExtent,
        );
        if (MediaQuery.disableAnimationsOf(context)) {
          scroll.jumpTo(target);
        } else {
          scroll.animateTo(
            target,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          );
        }
      });
    }

    final live = <Widget>[
      if (liveSites.isNotEmpty) ...[
        if (original)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Text(
              '直播',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
            ),
          )
        else
          _PlatformHeading(live: true, count: liveSites.length),
        platforms(liveSites),
      ],
    ];
    final vod = <Widget>[
      if (!original) _PlatformHeading(live: false, count: sites.length),
      platforms(visible),
      if (foldable)
        Padding(
          padding: EdgeInsets.only(top: original ? 0 : 12, bottom: 6),
          child: Semantics(
            expanded: expanded,
            button: true,
            child: Material(
              color: colors.surface,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(16),
              child: Builder(
                builder: (button) => InkWell(
                  key: const ValueKey('platform_fold'),
                  onTap: () => toggle(button),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 50),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              expanded
                                  ? '收起点播平台'
                                  : '展开其余 ${sites.length - _preview} 个平台',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: colors.primary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: expanded ? .5 : 0,
                            duration: const Duration(milliseconds: 200),
                            child: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: colors.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      if (showSaved)
        Padding(
          padding: EdgeInsets.only(top: foldable || original ? 6 : 12),
          child: const Row(
            children: [
              Expanded(child: _SavedShortcut(likes: false)),
              SizedBox(width: 12),
              Expanded(child: _SavedShortcut(likes: true)),
            ],
          ),
        ),
    ];
    return ListView(
      key: const PageStorageKey('home_platforms'),
      padding: EdgeInsets.fromLTRB(
        margin,
        4,
        margin,
        MediaQuery.viewPaddingOf(context).bottom + 20,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (appearance.liveFirst) ...live,
        ...vod,
        if (!appearance.liveFirst) ...live,
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android)
          const LaunchResetCard(),
      ],
    );
  }
}

class _SavedShortcut extends StatelessWidget {
  const _SavedShortcut({required this.likes});

  final bool likes;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tint = likes ? const Color(0xFFFF375F) : const Color(0xFF007AFF);
    final icon = DecoratedBox(
      decoration: BoxDecoration(
        color: tint.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: SizedBox.square(
        dimension: 38,
        child: Icon(
          likes ? Icons.favorite_rounded : Icons.history_rounded,
          size: 23,
          color: tint,
        ),
      ),
    );
    final label = Text(
      likes ? '喜欢' : '历史记录',
      textAlign: TextAlign.center,
      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
    );
    return Semantics(
      button: true,
      child: Material(
        color: colors.surface,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          key: ValueKey(likes ? 'home_likes' : 'home_history'),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SavedVideosPage(likes: likes),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 70),
            child: LayoutBuilder(
              builder: (context, box) {
                final stacked =
                    box.maxWidth <
                    74 + MediaQuery.textScalerOf(context).scale(16) * 4;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  child: stacked
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [icon, const SizedBox(height: 6), label],
                        )
                      : Row(
                          children: [
                            icon,
                            const SizedBox(width: 9),
                            Flexible(child: label),
                          ],
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _PlatformHeading extends StatelessWidget {
  const _PlatformHeading({required this.live, required this.count});
  final bool live;
  final int count;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 2, top: 2),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            if (live) ...[
              const Icon(
                Icons.sensors_rounded,
                color: Color(0xFFFF375F),
                size: 23,
              ),
              const SizedBox(width: 6),
            ],
            Text(
              live ? '直播' : '点播',
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 8),
            Text(
              '$count',
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
            const Spacer(),
            if (!live)
              TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const HiddenSitesPage()),
                ),
                child: const Text('管理', style: TextStyle(fontSize: 15)),
              ),
          ],
        ),
      ),
    );
  }
}

class _SiteTile extends StatelessWidget {
  const _SiteTile({
    required this.site,
    required this.down,
    required this.isDefaultLive,
    required this.compact,
    required this.layout,
    required this.onTap,
    required this.onLongPress,
  });

  final SiteDef site;
  final bool down;
  final bool isDefaultLive;
  final bool compact;
  final HomeLayout layout;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final original = layout == HomeLayout.original;
    final grouped = layout == HomeLayout.grouped;
    final live = site.kind == SiteKind.live;
    final caption = switch (site.id) {
      _ when down => onLongPress == null || compact ? '连接异常' : '连接异常，长按更换域名',
      _ when site.custom => '自定义平台',
      _ when isDefaultLive => '默认直播',
      'huangguo' => '短剧 · 分集',
      _ when original =>
        '${site.directoryTags.length} 个标签 · ${site.mirrors.length} 个域名',
      _ => '${site.directoryTags.length} 个标签',
    };
    final size = compact ? 38.0 : 40.0;
    final fill = live && !original && !grouped
        ? Color.alphaBlend(const Color(0x0DFF375F), colors.surface)
        : colors.surface;
    return Semantics(
      button: true,
      child: Material(
        color: fill,
        borderRadius: grouped ? BorderRadius.zero : BorderRadius.circular(18),
        clipBehavior: grouped ? Clip.none : Clip.antiAlias,
        child: InkWell(
          key: ValueKey('open_${site.id}'),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            constraints: BoxConstraints(
              minHeight: grouped ? 64 : (compact ? 70 : 76),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 15,
              vertical: grouped || compact ? 10 : 13,
            ),
            child: Row(
              children: [
                Opacity(
                  opacity: down ? .5 : 1,
                  child: SiteLogo(site: site, size: size, local: !original),
                ),
                SizedBox(width: compact ? 10 : 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        site.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: compact ? 15 : 16,
                          letterSpacing: -.25,
                          color: down
                              ? colors.onSurfaceVariant
                              : colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        caption,
                        maxLines: compact ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: down ? colors.error : colors.onSurfaceVariant,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!compact)
                  Icon(
                    down
                        ? Icons.cloud_off_outlined
                        : Icons.chevron_right_rounded,
                    color: down
                        ? colors.error
                        : colors.outline.withValues(alpha: .62),
                    size: 22,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
