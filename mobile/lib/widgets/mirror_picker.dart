import 'package:flutter/material.dart';

import '../services/mirror_ranker.dart';
import '../services/source_catalog.dart';
import '../utils/playback_helpers.dart';
import '../utils/url_text.dart';

/// 站点目录页右上角的域名选择面板。
///
/// 圆角面板 + radio 圆点选中 + 域名卡片列表。列出 [site] 的全部
/// 镜像域名 + 「自动优选」；选择固定在 MirrorRanker 的会话级 override
/// （进程存活期间该站点所有请求走所选域名，App 被杀后恢复自动优选）。
Future<void> showMirrorPickerSheet(BuildContext context, SiteDef site) async {
  final ranker = MirrorRanker.instance;
  final currentManual = ranker.manualBase(site.id);
  final mirrors = site.mirrors;
  String normalize(String b) => b.withoutTrailingSlash;

  final picked = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheet) {
      final colors = Theme.of(sheet).colorScheme;
      Widget option(String? base) {
        final automatic = base == null;
        final selected = automatic
            ? currentManual == null
            : currentManual == normalize(base);
        return ListTile(
          selected: selected,
          title: Text(automatic ? '自动优选（最快镜像）' : _hostOf(base)),
          subtitle: automatic ? const Text('按连接速度自动选择') : null,
          trailing: selected
              ? Icon(Icons.check_rounded, color: colors.primary)
              : null,
          onTap: () => Navigator.pop(sheet, base ?? ''),
        );
      }

      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${site.name} · 切换域名',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 16),
              Material(
                color: colors.surface,
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    option(null),
                    for (final base in mirrors) ...[
                      const Divider(indent: 16),
                      option(base),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  if (!context.mounted) return;
  if (picked == null) return; // dismissed — keep whatever was active
  if (picked.isEmpty) {
    ranker.clearManualBase(site.id);
    PlaybackHelpers.toast(context, '已恢复自动优选域名');
    return;
  }
  ranker.setManualBase(site.id, picked);
  PlaybackHelpers.toast(context, '已固定使用 ${_hostOf(picked)}，本次使用有效');
}

String _hostOf(String base) {
  final uri = Uri.tryParse(base);
  if (uri != null && uri.host.isNotEmpty) return uri.host;
  return base.replaceAll(RegExp(r'^https?://'), '');
}
