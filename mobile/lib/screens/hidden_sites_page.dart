import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/layout_settings.dart';
import '../services/source_catalog.dart';
import '../widgets/site_logo.dart';

/// Keep hidden cards in the reorderable list so enabling them restores their
/// position. A card swiped away on Home can be added back independently.
class HiddenSitesPage extends StatelessWidget {
  const HiddenSitesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final layout = context.watch<LayoutSettings>();
    final managed = layout.allManagedSites;
    final live = managed.where((s) => s.kind == SiteKind.live);
    final ordered = layout.enabledVideoIds
        .map(SourceCatalog.byId)
        .whereType<SiteDef>()
        .toList();
    final others = managed.where(
      (s) => s.kind == SiteKind.video && !ordered.contains(s),
    );
    final theme = Theme.of(context);

    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(10, 18, 10, 8),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 14,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    Widget tile(SiteDef site, {int? index}) {
      final removed =
          site.kind == SiteKind.video && !site.custom && index == null;
      final visible = !removed && !layout.isSiteHidden(site);
      final isDefault = layout.liveSite?.id == site.id;
      Future<void> change(bool show) async {
        if (removed && show) await layout.toggleVideoSite(site.id, true);
        final ok = await layout.setSiteHidden(site, !show);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('至少保留一个视频站点')));
        }
      }

      return Padding(
        key: ValueKey(site.id),
        padding: const EdgeInsets.only(bottom: 3),
        child: Material(
          color: theme.cardColor,
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(14),
          child: Row(
            children: [
              Expanded(
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 12, right: 4),
                  horizontalTitleGap: 10,
                  minLeadingWidth: 32,
                  leading: SiteLogo(site: site, size: 32, local: true),
                  title: Text(
                    site.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => change(!visible),
                ),
              ),
              if (site.kind == SiteKind.live && !site.custom)
                IconButton(
                  tooltip: isDefault ? '默认直播' : '设为默认直播',
                  color: theme.colorScheme.primary,
                  onPressed: visible ? () => layout.setLiveId(site.id) : null,
                  icon: Icon(
                    isDefault ? Icons.star_rounded : Icons.star_outline_rounded,
                  ),
                ),
              Semantics(
                label: '显示 ${site.name}',
                child: CupertinoSwitch(
                  key: ValueKey('visible_${site.id}'),
                  value: visible,
                  onChanged: change,
                ),
              ),
              if (index != null)
                ReorderableDragStartListener(
                  index: index,
                  child: const SizedBox.square(
                    dimension: 48,
                    child: Icon(
                      Icons.drag_handle_rounded,
                      semanticLabel: '拖动排序',
                    ),
                  ),
                )
              else
                const SizedBox(width: 12),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('管理平台')),
      body: SafeArea(
        top: false,
        child: ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
          buildDefaultDragHandles: false,
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading('直播 · 点星标设置默认平台'),
              for (final s in live) tile(s),
              heading('点播 · 拖动右侧把手排序'),
            ],
          ),
          itemCount: ordered.length,
          itemBuilder: (_, i) => tile(ordered[i], index: i),
          onReorderItem: (oldIndex, newIndex) {
            final ids = ordered.map((s) => s.id).toList();
            ids.insert(newIndex, ids.removeAt(oldIndex));
            layout.setEnabledVideoIds(ids);
          },
          footer: others.isEmpty
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    heading('自定义和已移除的平台'),
                    for (final s in others) tile(s),
                  ],
                ),
        ),
      ),
    );
  }
}
