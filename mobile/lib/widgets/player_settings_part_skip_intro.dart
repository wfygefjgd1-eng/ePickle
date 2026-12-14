part of 'player_settings_sheet.dart';

/// 「跳过片头」折叠配置：外层开关 + 展开后的分档规则输入。
/// 规则：视频时长超过对应档位阈值即跳过该档秒数，取满足的最大档；
/// 不足 45 秒不跳。第 1 档阈值按秒输入，第 2~4 档阈值按分钟输入
/// （支持小数，如 1.5 = 90 秒）。
class _SkipIntroGroup extends StatefulWidget {
  const _SkipIntroGroup({required this.settings});

  final AppSettings settings;

  @override
  State<_SkipIntroGroup> createState() => _SkipIntroGroupState();
}

class _SkipIntroGroupState extends State<_SkipIntroGroup> {
  bool _expanded = false;
  late final List<TextEditingController> _atCtrls;
  late final List<TextEditingController> _secCtrls;

  @override
  void initState() {
    super.initState();
    // skipIntroTiers 形如 (atSec, skipSec)；单文件分析下按位置访问更稳妥。
    final tiers = widget.settings.skipIntroTiers;
    _atCtrls = [
      for (var i = 0; i < tiers.length; i++)
        TextEditingController(
          text: i == 0 ? '${tiers[i].$1}' : _minutesLabel(tiers[i].$1),
        ),
    ];
    _secCtrls = [for (final t in tiers) TextEditingController(text: '${t.$2}')];
  }

  /// 分钟档显示：整分钟显示整数；非整分钟显示两位小数（去尾零），
  /// 保证按秒存储的历史值（如 90 → "1.5"）原样可见、编辑后按秒精确还原，
  /// 不再被 ~/60 截断成另一个值。
  static String _minutesLabel(int sec) {
    if (sec % 60 == 0) return '${sec ~/ 60}';
    var s = (sec / 60).toStringAsFixed(2);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }

  @override
  void dispose() {
    for (final c in _atCtrls) {
      c.dispose();
    }
    for (final c in _secCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _apply(TextEditingController c, Future<void> Function(int) setter) {
    final v = int.tryParse(c.text.trim());
    if (v == null || v <= 0) return;
    // ignore: unawaited_futures
    setter(v);
  }

  /// 分钟档输入：允许小数（"1.5" → 90 秒），按秒四舍五入后写回。
  void _applyMinutes(
    TextEditingController c,
    Future<void> Function(int) setter,
  ) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
    if (v == null || !(v * 60).isFinite || v <= 0) return;
    // ignore: unawaited_futures
    setter((v * 60).round());
  }

  void _onAtChanged(int index, TextEditingController c) {
    if (index == 0) {
      _apply(c, (v) => widget.settings.setSkipTierAtSec(index, v));
    } else {
      _applyMinutes(c, (v) => widget.settings.setSkipTierAtSec(index, v));
    }
  }

  void _onSecChanged(int index, TextEditingController c) =>
      _apply(c, (v) => widget.settings.setSkipTierSec(index, v));

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: ListTile(
                onTap: () => setState(() => _expanded = !_expanded),
                title: const Text('跳过片头'),
                subtitle: Text(_expanded ? '收起规则' : '查看分档规则'),
                trailing: AnimatedRotation(
                  turns: _expanded ? .5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: const Icon(Icons.expand_more),
                ),
              ),
            ),
            Semantics(
              label: '启用跳过片头',
              child: CupertinoSwitch(
                value: s.skipIntro,
                onChanged: s.setSkipIntro,
              ),
            ),
            const SizedBox(width: 16),
          ],
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '按视频时长选择符合条件的最高档。不足 ${s.skipIntroMinSec} 秒时不跳过。',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
                for (var i = 0; i < _atCtrls.length; i++) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _NumField(
                          controller: _atCtrls[i],
                          label: i == 0 ? '超过（秒）' : '超过（分钟）',
                          onChanged: (c) => _onAtChanged(i, c),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _NumField(
                          controller: _secCtrls[i],
                          label: '跳过（秒）',
                          onChanged: (c) => _onSecChanged(i, c),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
