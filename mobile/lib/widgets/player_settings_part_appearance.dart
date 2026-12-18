part of 'player_settings_sheet.dart';

/// The three presets are shortcuts to the same individual settings below.
class _AppearanceControls extends StatelessWidget {
  const _AppearanceControls(this.settings);

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final value = settings.appearance;
    final colors = Theme.of(context).colorScheme;
    final preset = value.preset;
    return _SettingsRows(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
          child: Row(
            children: [
              for (final tone in AppTone.values)
                Expanded(
                  child: _Choice(
                    label: tone.label,
                    selected: value.tone == tone,
                    onTap: () =>
                        settings.setAppearance(value.copyWith(tone: tone)),
                    child: _ToneIcon(tone),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
          child: Row(
            children: [
              for (final style in LayoutPreset.values)
                Expanded(
                  child: _Choice(
                    label: style.label,
                    selected: style == preset,
                    onTap: () =>
                        settings.setAppearance(value.withPreset(style)),
                    child: _LayoutPreview(style),
                  ),
                ),
            ],
          ),
        ),
        _SegmentRow<SearchLayout>(
          label: '搜索样式',
          selected: value.search,
          options: const {
            SearchLayout.unified: '新版',
            SearchLayout.original: '原版',
          },
          onChange: (search) =>
              settings.setAppearance(value.copyWith(search: search)),
        ),
        _Toggle(
          label: '首页显示历史记录和喜欢',
          value: settings.showSavedOnHome,
          onChanged: settings.setShowSavedOnHome,
        ),
        _GroupExpansion(
          title: '分别调整布局',
          subtitle: Text(preset?.label ?? '自定义'),
          children: [
            _SegmentRow<HomeLayout>(
              label: '首页平台',
              selected: value.home,
              options: const {
                HomeLayout.grid: '双列',
                HomeLayout.grouped: '分组',
                HomeLayout.original: '原版',
              },
              onChange: (home) =>
                  settings.setAppearance(value.copyWith(home: home)),
            ),
            _SegmentRow<TagLayout>(
              label: '标签导航',
              selected: value.tags,
              options: const {
                TagLayout.horizontal: '顶部横排',
                TagLayout.sidebar: '左侧栏',
              },
              onChange: (tags) =>
                  settings.setAppearance(value.copyWith(tags: tags)),
            ),
            _SegmentRow<VideoLayout>(
              label: '视频卡片',
              selected: value.videos,
              options: const {
                VideoLayout.grid: '网格',
                VideoLayout.list: '图文',
                VideoLayout.original: '原版',
              },
              onChange: (videos) =>
                  settings.setAppearance(value.copyWith(videos: videos)),
            ),
            _Toggle(
              label: '直播放在点播前面',
              value: value.liveFirst,
              onChanged: (first) =>
                  settings.setAppearance(value.copyWith(liveFirst: first)),
            ),
          ],
        ),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: colors.primary,
            minimumSize: const Size(double.infinity, 48),
          ),
          onPressed: () => settings.setAppearance(
            Appearance(
              search: SearchLayout.original,
              tone: value.tone == AppTone.orange
                  ? AppTone.orange
                  : AppTone.blue,
            ).withPreset(LayoutPreset.original),
          ),
          child: const Text('恢复上版外观'),
        ),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.child,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: selected ? colors.primary : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: child,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? colors.primary : colors.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToneIcon extends StatelessWidget {
  const _ToneIcon(this.tone);
  final AppTone tone;

  @override
  Widget build(BuildContext context) {
    final (surface, tint, icon) = switch (tone) {
      AppTone.system => (
        const Color(0xFFDDE4F0),
        const Color(0xFF354161),
        Icons.brightness_6_rounded,
      ),
      AppTone.light => (
        const Color(0xFFFFF3D6),
        const Color(0xFFD67D00),
        Icons.wb_sunny_rounded,
      ),
      AppTone.blue => (
        const Color(0xFF152A4C),
        const Color(0xFF80BCFF),
        Icons.nightlight_round,
      ),
      AppTone.orange => (
        const Color(0xFF262426),
        const Color(0xFFFF7C43),
        Icons.local_fire_department_rounded,
      ),
    };
    return Container(
      height: 36,
      width: 40,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Icon(icon, color: tint, size: 21),
    );
  }
}

class _LayoutPreview extends StatelessWidget {
  const _LayoutPreview(this.preset);
  final LayoutPreset preset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final grid = preset == LayoutPreset.cards;
    final grouped = preset == LayoutPreset.grouped;
    final rows = grouped ? 4 : 3;
    return Container(
      width: 78,
      height: 70,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 19,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurface,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const Spacer(),
              Icon(Icons.circle, size: 6, color: colors.primary),
            ],
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < rows; i++)
            Expanded(
              child: Row(
                children: [
                  for (var j = 0; j < (grid ? 2 : 1); j++)
                    Expanded(
                      child: Container(
                        margin: EdgeInsets.fromLTRB(
                          1,
                          grouped ? .35 : 1,
                          1,
                          grouped ? .35 : 1,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: BorderRadius.circular(grouped ? 1 : 3),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: i == 0 && preset != LayoutPreset.original
                                    ? const Color(0xFFFF5263)
                                    : colors.primary,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Container(
                                height: 2,
                                color: colors.outlineVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SegmentRow<T extends Object> extends StatelessWidget {
  const _SegmentRow({
    required this.label,
    required this.selected,
    required this.options,
    required this.onChange,
  });
  final String label;
  final T selected;
  final Map<T, String> options;
  final ValueChanged<T> onChange;
  @override
  Widget build(BuildContext context) {
    final title = Text(label, style: const TextStyle(fontSize: 15));
    final segments = CupertinoSlidingSegmentedControl<T>(
      groupValue: selected,
      onValueChanged: (v) {
        if (v != null) onChange(v);
      },
      children: {
        for (final e in options.entries)
          e.key: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Text(e.value, style: const TextStyle(fontSize: 13)),
          ),
      },
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: LayoutBuilder(
        builder: (context, size) =>
            size.maxWidth < 255 ||
                MediaQuery.textScalerOf(context).scale(15) > 18
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [title, const SizedBox(height: 5), segments],
              )
            : Row(
                children: [
                  title,
                  const SizedBox(width: 12),
                  Expanded(child: segments),
                ],
              ),
      ),
    );
  }
}
