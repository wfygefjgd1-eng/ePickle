part of 'player_settings_sheet.dart';

class _SettingsHeader extends StatelessWidget {
  const _SettingsHeader({required this.onCollapse});

  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: onCollapse == null
                  ? null
                  : TextButton(
                      onPressed: onCollapse,
                      child: const Text('收起', style: TextStyle(fontSize: 16)),
                    ),
            ),
          ),
          const Text(
            '设置',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('完成', style: TextStyle(fontSize: 16)),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    super.key,
    required this.section,
    required this.summary,
    required this.controller,
    required this.onExpansionChanged,
    required this.builder,
  });

  final _Section section;
  final String summary;
  final ExpansibleController controller;
  final ValueChanged<bool> onExpansionChanged;
  final WidgetBuilder builder;

  void _revealIfNeeded(BuildContext context, Duration duration) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || !controller.isExpanded) return;
      final position = Scrollable.of(context).position;
      // A drag begun during expansion takes precedence over auto-reveal.
      if (position.isScrollingNotifier.value) return;
      final box = context.findRenderObject()! as RenderBox;
      final top = RenderAbstractViewport.of(
        box,
      ).getOffsetToReveal(box, 0).offset;
      final bottom = top + box.size.height;
      if (top >= position.pixels &&
          bottom <= position.pixels + position.viewportDimension) {
        return;
      }
      position.ensureVisible(box, duration: duration, curve: Curves.easeOut);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: ValueKey('settings_${section.name}'),
          controller: controller,
          onExpansionChanged: onExpansionChanged,
          expansionAnimationStyle: AnimationStyle(duration: duration),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
          leading: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: section.tint,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(section.icon, size: 22, color: Colors.white),
          ),
          title: Text(
            section.title,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
          subtitle: Text(
            summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          trailing: AnimatedRotation(
            turns: controller.isExpanded ? .25 : 0,
            duration: duration,
            onEnd: () => _revealIfNeeded(context, duration),
            child: Icon(
              Icons.chevron_right_rounded,
              color: colors.onSurfaceVariant,
            ),
          ),
          children: [
            const Divider(indent: 16),
            Builder(builder: builder),
          ],
        ),
      ),
    );
  }
}

class _SettingsRows extends StatelessWidget {
  const _SettingsRows({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        children[i],
        if (i < children.length - 1) const Divider(indent: 16),
      ],
    ],
  );
}

class _GroupExpansion extends StatelessWidget {
  const _GroupExpansion({
    required this.title,
    this.subtitle,
    required this.children,
  });
  final String title;
  final Widget? subtitle;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: PageStorageKey('setting_$title'),
    tilePadding: const EdgeInsets.symmetric(horizontal: 16),
    childrenPadding: const EdgeInsets.only(bottom: 6),
    shape: const Border(),
    collapsedShape: const Border(),
    title: Text(title),
    subtitle: subtitle,
    children: children,
  );
}

class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: ListTile(
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      onTap: () => onChanged(!value),
    ),
  );
}

class _NumField extends StatelessWidget {
  const _NumField({
    required this.controller,
    required this.label,
    required this.onChanged,
  });
  final TextEditingController controller;
  final String label;
  final void Function(TextEditingController) onChanged;
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    style: const TextStyle(fontSize: 15),
    decoration: InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(fontSize: 13),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
    ),
    onChanged: (_) => onChanged(controller),
  );
}
