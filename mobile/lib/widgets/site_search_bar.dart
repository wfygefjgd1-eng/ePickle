import 'package:flutter/material.dart';

/// The specialist feeds have their own on-site search. Keep back navigation
/// visible even when a custom domain is very long or the keyboard is open.
class SiteSearchBar extends StatelessWidget implements PreferredSizeWidget {
  const SiteSearchBar({
    super.key,
    required this.title,
    required this.controller,
    required this.onSearch,
    this.onPrivacy,
  });

  final String title;
  final TextEditingController controller;
  final ValueChanged<String> onSearch;
  final VoidCallback? onPrivacy;

  @override
  Size get preferredSize => const Size.fromHeight(60);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      toolbarHeight: preferredSize.height,
      centerTitle: false,
      titleSpacing: 4,
      title: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              constraints.maxWidth < 240 ||
              MediaQuery.textScalerOf(context).scale(16) > 20;
          return Row(
            children: [
              if (!compact) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * .36,
                  ),
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: TextField(
                  controller: controller,
                  textInputAction: TextInputAction.search,
                  onSubmitted: onSearch,
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  style: const TextStyle(fontSize: 15, height: 1.2),
                  decoration: InputDecoration(
                    hintText: compact ? '搜索$title' : '站内搜索',
                    hintMaxLines: 1,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 9),
                    prefixIcon: const Icon(Icons.search_rounded, size: 21),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: controller,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: '清空搜索',
                              icon: const Icon(Icons.cancel, size: 19),
                              onPressed: () {
                                controller.clear();
                                onSearch('');
                              },
                            ),
                    ),
                    suffixIconConstraints: const BoxConstraints(minWidth: 0),
                  ),
                ),
              ),
            ],
          );
        },
      ),
      actions: [
        if (onPrivacy != null)
          IconButton(
            tooltip: '隐私会话',
            icon: const Icon(Icons.shield_outlined, size: 22),
            onPressed: onPrivacy,
          )
        else
          const SizedBox(width: 16),
      ],
    );
  }
}
