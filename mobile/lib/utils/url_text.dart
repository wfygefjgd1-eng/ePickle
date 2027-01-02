/// Cheap string helpers for URL bases.
///
/// Dart's `RegExp(...)` factory has no cache, so inline
/// `replaceAll(RegExp(r'/$'), '')` re-parses and re-compiles the pattern on
/// every call. These run in per-tile build paths and mirror-ranking loops, so
/// they use plain string checks instead.
extension UrlBaseText on String {
  /// Drops exactly one trailing `/`, matching the old
  /// `replaceAll(RegExp(r'/$'), '')` behaviour (`a//` → `a/`).
  String get withoutTrailingSlash =>
      endsWith('/') ? substring(0, length - 1) : this;
}
