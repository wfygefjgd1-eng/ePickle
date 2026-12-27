import 'package:flutter/material.dart';
import '../services/launch_reset.dart';

class LaunchResetCard extends StatefulWidget {
  const LaunchResetCard({super.key});
  @override
  State<LaunchResetCard> createState() => _LaunchResetCardState();
}

class _LaunchResetCardState extends State<LaunchResetCard> {
  bool saving = false;

  Future<void> toggle(bool next) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await LaunchReset.save(next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('开关未保存，请重试')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ValueListenableBuilder<bool>(
          valueListenable: LaunchReset.enabled,
          builder: (context, on, _) => Column(
            children: [
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 4,
                ),
                secondary: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.restart_alt_rounded, color: colors.primary),
                ),
                title: const Text(
                  '冷启动自动重置',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                ),
                subtitle: Text(
                  on ? '完全退出再打开时，清除记录、喜欢、登录和设置。' : '重新打开时保留记录和设置。',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
                value: on,
                onChanged: saving ? null : toggle,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.info_outline_rounded, size: 18),
                    label: const Text('查看重置范围'),
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('冷启动自动重置'),
                        content: const Text(
                          '开启后，下次应用进程从头启动时，会清除观看和搜索记录、喜欢、自定义平台、登录状态、偏好设置及缓存，无法恢复。切回前台不会触发。关闭后会一直保留这个选择。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('知道了'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
