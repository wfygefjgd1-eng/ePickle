import 'package:flutter/material.dart';

/// The same editable control is used on Home and on the results route.
class GlobalSearchField extends StatelessWidget {
  const GlobalSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSearch,
    this.onClear,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSearch;
  final VoidCallback? onClear;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return TextFieldTapRegion(
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, child) => Material(
          key: const ValueKey('global_search_surface'),
          color: colors.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(17),
            side: BorderSide(
              color: focusNode.hasFocus
                  ? colors.primary.withValues(alpha: .55)
                  : colors.outlineVariant.withValues(alpha: .65),
            ),
          ),
          child: child,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 50),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  autofocus: autofocus,
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.25,
                    color: colors.onSurface,
                  ),
                  cursorColor: colors.primary,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => onSearch(),
                  onTapOutside: (_) => focusNode.unfocus(),
                  onChanged: (text) {
                    if (text.isEmpty) onClear?.call();
                  },
                  decoration: InputDecoration(
                    hintText: '搜索全部平台',
                    hintMaxLines: 1,
                    hintStyle: TextStyle(color: colors.onSurfaceVariant),
                    filled: false,
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 23,
                      color: colors.onSurfaceVariant,
                    ),
                    prefixIconConstraints: const BoxConstraints(minWidth: 42),
                    suffixIconConstraints: const BoxConstraints(minWidth: 0),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: controller,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: '清空搜索',
                              color: colors.onSurfaceVariant,
                              icon: const Icon(Icons.cancel_rounded, size: 19),
                              onPressed: () {
                                controller.clear();
                                onClear?.call();
                                focusNode.requestFocus();
                              },
                            ),
                    ),
                  ),
                ),
              ),
              Container(width: 1, height: 20, color: colors.outlineVariant),
              Tooltip(
                message: '搜索',
                excludeFromSemantics: true,
                child: TextButton(
                  key: const ValueKey('submit_search'),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.primary,
                    minimumSize: const Size(64, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: const RoundedRectangleBorder(),
                  ),
                  onPressed: onSearch,
                  child: const Text(
                    '搜索',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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
